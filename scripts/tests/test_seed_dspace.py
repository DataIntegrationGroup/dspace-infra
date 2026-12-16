"""scripts/seed_dspace.py against a fake DSpace REST API and a stubbed GeoInfo.

    GEOINFO_PARSER=/path/to/invenio-infra/scripts/seed_geoinfo.py \
        python3 -m unittest discover -s scripts/tests

Without GEOINFO_PARSER the pinned copy is downloaded from GitHub (once, then cached).
"""

import io
import json
import re
import sys
import threading
import unittest
import uuid
from contextlib import redirect_stdout
from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer
from pathlib import Path

sys.path.insert(0, str(Path(__file__).resolve().parents[1]))
import seed_dspace  # noqa: E402

FIELDS = {"dc": ["title", "contributor.author", "contributor.editor", "contributor.other", "date.issued",
                 "publisher", "type", "language.iso", "description.abstract", "description",
                 "description.tableofcontents", "description.sponsorship", "identifier.other",
                 "identifier.doi", "identifier.isbn", "identifier.issn", "relation.ispartofseries",
                 "relation.ispartof", "relation.replaces", "relation.isreplacedby", "relation.uri",
                 "subject", "coverage.spatial", "format.extent", "rights", "rights.uri", "identifier.uri"],
          "dcterms": [], "oaire": ["citation.title", "citation.volume"], "nmbgmr": []}


class FakeDSpace:
    """Just enough of /server/api for the seeder, with CSRF and Bearer checks."""

    def __init__(self):
        self.objs = {}       # uuid -> dict (communities, collections, items, bundles, bitstreams)
        self.children = {}   # parent uuid -> [uuid]
        self.logos = set()
        self.mapped = {}     # item uuid -> [collection uuid]
        self.schemas = [{"id": 1, "prefix": "dc"}, {"id": 2, "prefix": "dcterms"}, {"id": 3, "prefix": "oaire"}]
        self.csrf = "csrf-1"
        self.calls = []

    def new(self, kind, parent=None, **fields):
        u = str(uuid.uuid4())
        self.objs[u] = {"uuid": u, "id": u, "type": kind, **fields}
        self.children.setdefault(parent, []).append(u)
        return self.objs[u]

    def kids(self, parent, kind):
        return [self.objs[u] for u in self.children.get(parent, []) if self.objs[u]["type"] == kind]


def page(key, items):
    return {"_embedded": {key: items}, "page": {"totalPages": 1, "totalElements": len(items)}}


def make_handler(fake):
    class H(BaseHTTPRequestHandler):
        def log_message(self, *a):
            pass

        def reply(self, code, body=None, headers=None):
            data = json.dumps(body).encode() if body is not None else b""
            self.send_response(code)
            for k, v in (headers or {}).items():
                self.send_header(k, v)
            self.send_header("Content-Length", str(len(data)))
            self.end_headers()
            self.wfile.write(data)

        def handle_any(self, method):
            path, _, query = self.path.partition("?")
            q = dict(p.split("=", 1) for p in query.split("&") if "=" in p)
            n = int(self.headers.get("Content-Length") or 0)
            body = self.rfile.read(n) if n else b""
            fake.calls.append((method, path))
            p = path[len("/server/api"):]
            if method != "GET":
                if self.headers.get("X-XSRF-TOKEN") != fake.csrf or \
                        f"DSPACE-XSRF-COOKIE={fake.csrf}" not in (self.headers.get("Cookie") or ""):
                    return self.reply(403, {"message": "Invalid CSRF token"})
            if p == "/authn/status":
                return self.reply(200, {"authenticated": self.headers.get("Authorization") == "Bearer jwt"},
                                  {"DSPACE-XSRF-TOKEN": fake.csrf})
            if p == "/authn/login":
                assert b"password=secret" in body
                fake.csrf = "csrf-2"  # DSpace rotates the token at login
                return self.reply(200, None, {"Authorization": "Bearer jwt", "DSPACE-XSRF-TOKEN": fake.csrf})
            if method != "GET" and self.headers.get("Authorization") != "Bearer jwt":
                return self.reply(401, {"message": "no"})
            if p == "/core/metadataschemas":
                if method == "POST":
                    d = json.loads(body)
                    fake.schemas.append({"id": len(fake.schemas) + 1, **d})
                    return self.reply(201, fake.schemas[-1])
                return self.reply(200, page("metadataschemas", fake.schemas))
            if p == "/core/metadatafields" and method == "POST":
                schema = next(x for x in fake.schemas if str(x["id"]) == q["schemaId"])
                FIELDS[schema["prefix"]].append(json.loads(body)["element"])
                return self.reply(201, {})
            if p == "/core/metadatafields/search/bySchema":
                items = []
                for f in FIELDS[q["schema"]]:
                    el, _, qual = f.partition(".")
                    items.append({"element": el, "qualifier": qual or None})
                return self.reply(200, page("metadatafields", items))
            if p == "/core/communities/search/top":
                return self.reply(200, page("communities", fake.kids(None, "community")))
            m = re.fullmatch(r"/core/communities/([^/]+)/(subcommunities|collections)", p)
            if m:
                kind = "community" if m.group(2) == "subcommunities" else "collection"
                return self.reply(200, page(m.group(2), fake.kids(m.group(1), kind)))
            m = re.fullmatch(r"/core/(communities|collections)/([^/]+)/logo", p)
            if m:
                if method == "POST":
                    assert b"image/png" in body
                    fake.logos.add(m.group(2))
                    return self.reply(201, {})
                return self.reply(200, {"name": "logo"}) if m.group(2) in fake.logos else self.reply(204)
            if p in ("/core/communities", "/core/collections") and method == "POST":
                d = json.loads(body)
                kind = "community" if p.endswith("communities") else "collection"
                return self.reply(201, fake.new(kind, q.get("parent"), name=d["name"], metadata=d["metadata"]))
            if p == "/discover/search/objects":
                items = [o for o in fake.objs.values() if o["type"] == "item"]
                found = page("objects", [{"_embedded": {"indexableObject": i}} for i in items])
                return self.reply(200, {"_embedded": {"searchResult": found}})  # as DSpace nests it
            if p == "/core/items" and method == "POST":
                d = json.loads(body)
                assert d["inArchive"] is True
                md = dict(d["metadata"])
                md["dc.identifier.uri"] = [{"value": "http://hdl.handle.net/123/1"}]
                return self.reply(201, fake.new("item", q["owningCollection"], name=d["name"], metadata=md,
                                                inArchive=True, discoverable=True, withdrawn=False))
            m = re.fullmatch(r"/core/items/([^/]+)", p)
            if m:
                if method == "PUT":
                    d = json.loads(body)
                    fake.objs[m.group(1)]["metadata"] = d["metadata"]
                return self.reply(200, fake.objs[m.group(1)])
            m = re.fullmatch(r"/core/items/([^/]+)/bundles", p)
            if m:
                if method == "POST":
                    return self.reply(201, fake.new("bundle", m.group(1), name=json.loads(body)["name"]))
                return self.reply(200, page("bundles", fake.kids(m.group(1), "bundle")))
            m = re.fullmatch(r"/core/bundles/([^/]+)/bitstreams", p)
            if m:
                if method == "POST":
                    props = json.loads(re.search(rb'name="properties"\r\nContent-Type: application/json\r\n\r\n(.*?)\r\n--',
                                                 body, re.S).group(1))
                    return self.reply(201, fake.new("bitstream", m.group(1), name=props["name"]))
                return self.reply(200, page("bitstreams", fake.kids(m.group(1), "bitstream")))
            m = re.fullmatch(r"/core/items/([^/]+)/mappedCollections", p)
            if m:
                if method == "POST":
                    assert self.headers.get("Content-Type") == "text/uri-list"
                    fake.mapped.setdefault(m.group(1), []).extend(
                        line.rsplit("/", 1)[-1] for line in body.decode().split("\n"))
                    return self.reply(204)
                cols = [fake.objs[c] for c in fake.mapped.get(m.group(1), [])]
                return self.reply(200, page("mappedCollections", cols))
            return self.reply(404, {"message": f"no route {method} {p}"})

        def do_GET(self):
            self.handle_any("GET")

        def do_POST(self):
            self.handle_any("POST")

        def do_PUT(self):
            self.handle_any("PUT")
    return H


PUB = {
    "series": "ofr", "number": "615", "url": "https://geoinfo.nmt.edu/publications/openfile/details.cfml?Volume=615",
    "title": "Groundwater levels in the Estancia Basin", "authors": "Koning, Daniel J. and Timmons, Stacy",
    "year": "2019", "abstract": "<p>Water levels in Torrance County aquifer wells.</p>",
    "doi": "10.58799/OFR-615", "supplements": ["12"],
    "files": [{"url": "https://geoinfo.nmt.edu/publications/openfile/downloads/600-699/615/ofr_615.pdf",
               "size": 1000, "description": "Report"}],
    "physical": "54 p.", "revised": None, "scale": None, "footprint": None,
    "cover": "https://geoinfo.nmt.edu/publications/openfile/covers/615.jpg",
    "order_url": None, "isbns": [], "editions": [], "relations": [("isobsoletedby", "https://x/1")],
    "edited": False, "contents": [], "copublishers": [], "co_series": [], "requesters": None,
    "notes": {}, "counties": ["Torrance"], "quadrangles": [],
}


class SeedTest(unittest.TestCase):
    @classmethod
    def setUpClass(cls):
        cls.g = seed_dspace.load_geoinfo()

    def setUp(self):
        self.fake = FakeDSpace()
        self.server = ThreadingHTTPServer(("127.0.0.1", 0), make_handler(self.fake))
        threading.Thread(target=self.server.serve_forever, daemon=True).start()
        self.base = f"http://127.0.0.1:{self.server.server_port}"
        g = self.g
        self.saved = {k: getattr(g, k) for k in ("fetch_publication", "list_numbers", "download")}
        FIELDS["nmbgmr"] = []
        g.fetch_publication = lambda key, number: dict(PUB)
        g.list_numbers = lambda key, quiet=False: ["615"]
        g.download = lambda url, **kw: b"\x89PNG logo" if url.endswith(".png") else b"%PDF-1.4 data"

    def tearDown(self):
        self.server.shutdown()
        self.server.server_close()
        for k, v in self.saved.items():
            setattr(self.g, k, v)

    def run_main(self, *argv):
        env = {"DSPACE_URL": self.base, "DSPACE_EMAIL": "admin@example.edu", "DSPACE_PASSWORD": "secret"}
        old_argv, old_env = sys.argv, dict(seed_dspace.os.environ)
        sys.argv = ["seed_dspace.py", *argv]
        seed_dspace.os.environ.update(env)
        out = io.StringIO()
        try:
            with redirect_stdout(out):
                seed_dspace.main()
        finally:
            sys.argv = old_argv
            seed_dspace.os.environ.clear()
            seed_dspace.os.environ.update(old_env)
        return out.getvalue()

    def test_metadata(self):
        md = seed_dspace.to_dspace(dict(PUB))
        self.assertEqual(md["dc.title"], ["Groundwater levels in the Estancia Basin (Open-file Report 615)"])
        self.assertEqual(md["dc.contributor.author"], ["Koning, Daniel J.", "Timmons, Stacy"])
        self.assertEqual(md["dc.relation.ispartofseries"], ["Open-file Report;615"])
        self.assertEqual(md["dc.identifier.doi"], ["https://doi.org/10.58799/OFR-615"])
        self.assertEqual(md["dc.description.abstract"], ["Water levels in Torrance County aquifer wells."])
        self.assertEqual(md["dc.relation.isreplacedby"], ["https://x/1"])
        self.assertIn("Torrance County (N.M.)", md["dc.coverage.spatial"])
        self.assertIn("Hydrogeology & Water Resources", md["dc.subject"])
        self.assertEqual(md["dc.type"], ["Technical Report"])
        self.assertEqual(md["nmbgmr.series"], ["Open-file Report"])
        self.assertEqual(md["nmbgmr.county"], ["Torrance"])

    def test_lettered_volume_keeps_only_its_files(self):
        base = "https://geoinfo.nmt.edu/publications/openfile/downloads/400-499/444/"
        files = [{"url": base + n, "size": 1} for n in
                 ("ofr_444a.pdf", "ofr_444e.pdf", "ofr_444h.pdf", "ofr_444H_logs.zip", "ofr_4444b.pdf", "plate1.pdf")]
        kept = [seed_dspace.file_name(f["url"]) for f in seed_dspace.own_files(dict(PUB, number="444H", files=files))]
        self.assertEqual(kept, ["ofr_444h.pdf", "ofr_444H_logs.zip", "ofr_4444b.pdf", "plate1.pdf"])
        self.assertEqual(len(seed_dspace.own_files(dict(PUB, number="444", files=files))), len(files))

    def test_unknown_year_and_journal(self):
        pub = dict(PUB, series="nmg", number="v44n1.24", year=self.g.UNKNOWN_YEAR,
                   journal={"title": "New Mexico Geology", "volume": "44", "issue": "1", "pages": "24-31",
                            "issn": "2837-6420"})
        md = seed_dspace.to_dspace(pub)
        self.assertNotIn("dc.date.issued", md)
        self.assertEqual(md["dc.title"], [PUB["title"]])  # articles keep their own title
        self.assertEqual(md["oaire.citation.endPage"], ["31"])
        self.assertEqual(md["dc.relation.ispartof"], ["New Mexico Geology, v. 44, no. 1, p. 24-31"])

    def test_dry_run_needs_no_dspace(self):
        out = self.run_main("--series", "ofr", "--count", "1", "--dry-run")
        self.assertIn("dc.contributor.author: Koning, Daniel J. | Timmons, Stacy", out)
        self.assertEqual(self.fake.calls, [])

    def test_seed_then_rerun(self):
        out = self.run_main("--series", "ofr", "--count", "1")
        self.assertIn("+ Open-file Report 615", out, out)
        f = self.fake
        items = [o for o in f.objs.values() if o["type"] == "item"]
        self.assertEqual(len(items), 1)
        item = items[0]
        owner = next(p for p, kids in f.children.items() if item["uuid"] in kids)
        self.assertEqual(f.objs[owner]["name"], "Open-file Reports")
        names = {b["name"]: [x["name"] for x in f.kids(b["uuid"], "bitstream")] for b in f.kids(item["uuid"], "bundle")}
        self.assertEqual(names, {"ORIGINAL": ["ofr_615.pdf"], "THUMBNAIL": ["ofr_615.pdf.jpg"]})
        topic = f.objs[f.mapped[item["uuid"]][0]]["name"]
        self.assertEqual(topic, "Hydrogeology & Water Resources")
        self.assertTrue(f.logos)
        # the nmbgmr schema is created on the first run, so its fields are kept
        self.assertEqual(item["metadata"]["nmbgmr.series"][0]["value"], "Open-file Report")
        self.assertEqual(sorted(FIELDS["nmbgmr"]), ["county", "series"])
        # fields missing from the registry (dcterms.spatial etc.) are dropped, not sent
        self.assertNotIn("oaire.citation.issue", item["metadata"])

        out = self.run_main("--series", "ofr", "--count", "1")
        self.assertIn("= Open-file Report 615: already imported", out, out)
        self.assertEqual(len([o for o in f.objs.values() if o["type"] == "item"]), 1)
        self.assertEqual(len([o for o in f.objs.values() if o["type"] == "collection"]),
                         sum(len(k) for _, _, k in seed_dspace.groups()) + len(self.g.TOPICS))

        self.run_main("--series", "ofr", "--count", "1", "--update")
        md = f.objs[item["uuid"]]["metadata"]
        self.assertEqual(md["dc.identifier.uri"][0]["value"], "http://hdl.handle.net/123/1")  # kept
        self.assertEqual(md["dc.title"][0]["value"], "Groundwater levels in the Estancia Basin (Open-file Report 615)")


if __name__ == "__main__":
    unittest.main()
