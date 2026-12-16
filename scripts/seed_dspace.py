#!/usr/bin/env python3
"""Seed DSpace with NMBGMR publications from GeoInfo, the way invenio-infra seeds InvenioRDM.

GeoInfo (https://geoinfo.nmt.edu) is read by invenio-infra's own importer,
scripts/seed_geoinfo.py, loaded as a library at a pinned commit (INVENIO_INFRA_COMMIT), so
both repositories get the same publications, authors, abstracts, DOIs, counties, map
footprints and source corrections. This script only maps them to DSpace and writes them
through the REST API (/server/api):

    New Mexico Bureau of Geology and Mineral Resources    community (logo from invenio-infra)
      Reports and Bulletins                               sub-community
        Open-file Reports, Bulletins, Circulars, ...      one collection per GeoInfo series
      Geologic and Resource Maps / Water Resources / Journals and Magazines / ...
    Topics                                                community
      Hydrogeology & Water Resources, Petroleum & Energy, ...   one collection per topic

Each publication is an item in its series' collection, also mapped into the topic
collections its title and abstract match (the same keywords as Invenio's topic communities).
Its files go in the ORIGINAL bundle and GeoInfo's cover image in THUMBNAIL, named so DSpace
shows it as the item's thumbnail. The backend's hourly `dspace filter-media` adds the rest of
the thumbnails and the text for full-text search (README, "Seeding from GeoInfo").

Standard library only. Needs a DSpace administrator's e-mail and password (DSpace has no
personal access tokens). Polite: one request per second to geoinfo.nmt.edu.

    python3 scripts/seed_dspace.py --count 3 --dry-run          # preview; needs no DSpace
    export DSPACE_URL=https://136-110-240-13.sslip.io DSPACE_EMAIL=you@nmt.edu
    printf "DSpace password: "; read -rs DSPACE_PASSWORD; echo; export DSPACE_PASSWORD
    python3 scripts/seed_dspace.py --series ofr,gm --count 5

Re-running is safe: items are matched on their GeoInfo URL (dc.identifier.other), so none is
duplicated. An item imported without files gets them on the next run; --update rewrites the
metadata this script manages and keeps everything else (handle, dates, provenance).
"""

from __future__ import annotations

import argparse
import hashlib
import html
import importlib.util
import json
import os
import re
import sys
import time
import urllib.error
import urllib.parse
import urllib.request
import uuid
from pathlib import Path

# invenio-infra's GeoInfo importer, pinned. To move to a newer one: set the commit, then
# `curl -s <RAW>/scripts/seed_geoinfo.py | sha256sum` for PARSER_SHA256.
INVENIO_INFRA_COMMIT = "cb136f6e8c6eca7776a606ed0a1df90fb57bc17e"
PARSER_SHA256 = "8960a2bfefb245c393b6acf0c8e000238b527fe61f37c2762c971d974a890a6c"
RAW = f"https://raw.githubusercontent.com/DataIntegrationGroup/invenio-infra/{INVENIO_INFRA_COMMIT}/scripts/"
USER_AGENT = "dspace-infra-seed/0.1 (DSpace importer)"

g = None  # the seed_geoinfo module, set by load_geoinfo()


def load_geoinfo():
    """Import invenio-infra's seed_geoinfo.py: GEOINFO_PARSER if set (a local copy, not
    checked), else the pinned copy, downloaded once and checked against PARSER_SHA256."""
    global g
    if g is not None:
        return g
    path = os.environ.get("GEOINFO_PARSER")
    if path:
        path = Path(path)
    else:
        cache = Path(os.environ.get("XDG_CACHE_HOME") or Path.home() / ".cache") / "dspace-infra"
        path = cache / f"seed_geoinfo-{INVENIO_INFRA_COMMIT[:12]}.py"
        if not path.exists():
            req = urllib.request.Request(RAW + "seed_geoinfo.py", headers={"User-Agent": USER_AGENT})
            with urllib.request.urlopen(req, timeout=60) as resp:
                content = resp.read()
            digest = hashlib.sha256(content).hexdigest()
            if digest != PARSER_SHA256:
                sys.exit(f"seed_geoinfo.py at {INVENIO_INFRA_COMMIT[:12]} has sha256 {digest}, "
                         f"expected {PARSER_SHA256}; not using it")
            cache.mkdir(parents=True, exist_ok=True)
            path.write_bytes(content)
    spec = importlib.util.spec_from_file_location("seed_geoinfo", path)
    module = importlib.util.module_from_spec(spec)
    sys.modules["seed_geoinfo"] = module
    spec.loader.exec_module(module)
    module.USER_AGENT = USER_AGENT  # GeoInfo's logs tell this importer from Invenio's
    g = module
    return g


# --------------------------------------------------------------------------- structure

TOP = {
    "name": "New Mexico Bureau of Geology and Mineral Resources",
    "logo": "nmbgmr",
    "abstract": "Publications of the New Mexico Bureau of Geology and Mineral Resources, "
                "imported from GeoInfo (geoinfo.nmt.edu).",
    "intro": """<p>Publications of the <strong>New Mexico Bureau of Geology and Mineral Resources</strong>,
the state geological survey and a research and service division of New Mexico Tech.</p>
<p>Each GeoInfo series is a collection, grouped below by kind: reports and bulletins, geologic and
resource maps, water resources, the journal and magazines, guidebooks and the Mineral Symposium.
The same publications are also gathered by subject under <em>Topics</em>.</p>""",
}
TOPICS_COMMUNITY = {
    "name": "Topics",
    "abstract": "Bureau publications gathered by subject: water, energy, minerals, mapping and geothermal.",
    "intro": "<p>Bureau publications gathered by subject. A publication is in its series' collection "
             "and in every topic its title and abstract match.</p>",
}
# Sub-communities of TOP and the GeoInfo series (seed_geoinfo.SERIES keys) they hold.
GROUPS = [
    ("Reports and Bulletins", "Open-file Reports, Bulletins, Circulars, Memoirs and argon data reports.",
     ["ofr", "bulletin", "circular", "memoir", "ar"]),
    ("Geologic and Resource Maps", "Geologic maps (GM and Open-file series) and Resource Maps.",
     ["gm", "ofgm", "rm"]),
    ("Water Resources", "Hydrologic and Groundwater Reports and Hydrogeologic Sheets.",
     ["hr", "gw", "hs"]),
    ("Journals and Magazines", "New Mexico Geology, Lite Geology, New Mexico Earth Matters and Isochron/West.",
     ["nmg", "lg", "em", "iw"]),
    ("Guidebooks", "Scenic Trips to the Geologic Past and the Decision-Makers Field Guides.",
     ["st", "dm"]),
    ("New Mexico Mineral Symposium", "Abstracts and Program and Abstracts volumes of the Mineral Museum's "
     "annual symposium.", ["nmms", "nmmsv"]),
]
COLLECTION_NAMES = {
    "nmg": "New Mexico Geology", "lg": "Lite Geology", "em": "New Mexico Earth Matters",
    "iw": "Isochron/West", "nmms": "Symposium Abstracts", "nmmsv": "Program and Abstracts Volumes",
}
DEFAULT_SERIES = "ofr,bulletin,circular,memoir,ofgm,gm,nmg,hr,gw,hs,rm,ar,lg,em,st,dm,iw,nmms,nmmsv"

DC_TYPES = {  # Invenio resource type -> dc.type (DSpace's submission form list)
    "publication-report": "Technical Report", "publication-book": "Book", "image-map": "Map",
    "publication-article": "Article", "publication-journal": "Other",
    "publication-conferencepaper": "Other", "publication-conferenceproceeding": "Other",
}
RELATION_FIELDS = {"obsoletes": "dc.relation.replaces", "isobsoletedby": "dc.relation.isreplacedby",
                   "ispartof": "dc.relation.ispartof"}
# Fields this script writes. --update replaces these and leaves the rest of an item alone.
MANAGED = [
    "dc.title", "dc.contributor.author", "dc.contributor.editor", "dc.contributor.other",
    "dc.date.issued", "dc.publisher", "dc.type", "dc.language.iso", "dc.description.abstract",
    "dc.description", "dc.description.tableofcontents", "dc.description.sponsorship",
    "dc.identifier.other", "dc.identifier.doi", "dc.identifier.isbn", "dc.identifier.issn",
    "dc.relation.ispartofseries", "dc.relation.ispartof", "dc.relation.replaces",
    "dc.relation.isreplacedby", "dc.relation.uri", "dc.subject", "dc.coverage.spatial",
    "dc.format.extent", "dc.rights", "dc.rights.uri", "dcterms.spatial",
    "oaire.citation.title", "oaire.citation.volume", "oaire.citation.issue",
    "oaire.citation.startPage", "oaire.citation.endPage", "oaire.citation.edition",
    "nmbgmr.series", "nmbgmr.county",
]

# Search facets that match Invenio's custom fields (nmbgmr:series, nmbgmr:counties). DSpace's
# Dublin Core has no field for either on its own (dc.relation.ispartofseries is "Series;number",
# dc.coverage.spatial mixes counties and quadrangles), so they get a schema of their own, which
# this script creates. envs/prod/app/config/nmbgmr-discovery.xml makes them facets.
NMBGMR_SCHEMA = {"prefix": "nmbgmr", "namespace": "https://geoinfo.nmt.edu/schema/nmbgmr/"}
NMBGMR_FIELDS = {
    "series": "GeoInfo publication series, e.g. Open-file Report. Search facet.",
    "county": "New Mexico county the publication covers, e.g. Socorro. Search facet.",
}


def collection_name(key):
    return COLLECTION_NAMES.get(key) or g.plural(key)


def groups():
    """GROUPS plus any series seed_geoinfo has that GROUPS doesn't name yet."""
    placed = {k for _, _, keys in GROUPS for k in keys}
    rest = [k for k in g.SERIES if k not in placed]
    return GROUPS + ([("Other Series", "Other GeoInfo series.", rest)] if rest else [])


def topics_for_text(title, abstract):
    return g.topics_for({"series": "ofr", "title": title or "", "abstract": abstract or ""})


# --------------------------------------------------------------------------- metadata


def plain(fragment):
    return g.text(fragment or "")


def person_name(c):
    p = c["person_or_org"]
    if p.get("type") == "organizational" or not p.get("family_name"):
        return p.get("name") or p.get("family_name")
    return f"{p['family_name']}, {p['given_name']}" if p.get("given_name") else p["family_name"]


def to_dspace(pub):
    """A GeoInfo publication (seed_geoinfo.fetch_publication) as DSpace metadata:
    {field: [values]}."""
    s = g.SERIES[pub["series"]]
    md = {}

    def add(field, *values):
        for v in values:
            v = v.strip() if isinstance(v, str) else v
            if v and v not in md.setdefault(field, []):
                md[field].append(v)

    standalone = s.get("journal") or s.get("magazine")
    add("dc.title", pub["title"] if standalone else f"{pub['title']} ({s['name']} {pub['number']})")
    creators = pub.get("creators") or g.parse_authors(pub["authors"]) or [
        {"person_or_org": {"type": "organizational", "name": g.PUBLISHER}}]
    edited = pub.get("edited") or re.search(r"[\[(]\s*eds?\.?\s*[\])]|\beditors?\b", pub.get("authors") or "", re.I)
    for c in creators:
        personal = c["person_or_org"].get("type") == "personal"
        add("dc.contributor.editor" if edited and personal else "dc.contributor.author", person_name(c))
    for c in g.contributors_for(pub, creators):
        add("dc.contributor.editor" if c.get("role", {}).get("id") == "editor" else "dc.contributor.other",
            person_name(c))
    year = str(pub.get("year") or "")
    if re.fullmatch(r"\d{4}(-\d\d(-\d\d)?)?", year):  # not the "1927/2026" unknown-year range
        add("dc.date.issued", year)
    add("dc.publisher", g.PUBLISHER)
    add("dc.type", DC_TYPES.get(s["resource_type"], "Other"))
    add("dc.language.iso", "en")
    add("dc.description.abstract", plain(pub.get("abstract") or g.generated_description(pub)))
    add("dc.relation.ispartofseries", f"{s['cf_series']};{pub['number']}")
    add("dc.identifier.other", pub["url"])  # the match key for re-runs
    if pub.get("doi"):
        add("dc.identifier.doi", "https://doi.org/" + pub["doi"])
    add("dc.identifier.isbn", *(pub.get("isbns") or []))

    j = pub.get("journal")
    if j:
        add("oaire.citation.title", j.get("title"))
        add("oaire.citation.volume", str(j.get("volume") or ""))
        add("oaire.citation.issue", str(j.get("issue") or ""))
        pages = re.findall(r"\d+", str(j.get("pages") or ""))
        if pages:
            add("oaire.citation.startPage", pages[0])
            add("oaire.citation.endPage", pages[-1])
        add("dc.identifier.issn", j.get("issn"))
        citation = ", ".join(x for x in [j.get("title"), j.get("volume") and f"v. {j['volume']}",
                                         j.get("issue") and f"no. {j['issue']}",
                                         j.get("pages") and f"p. {j['pages']}"] if x)
        add("dc.relation.ispartof", citation)
    add("oaire.citation.edition", pub.get("edition"))

    for rel, url in pub.get("relations") or []:
        add(RELATION_FIELDS.get(rel, "dc.relation.uri"), url)
    add("dc.relation.uri", *(g.REPOSITORY.format(rid=r) for r in pub.get("supplements") or []))

    for part in pub.get("contents") or []:
        label = f"{part['label']}. " if part.get("label") else ""
        add("dc.description.tableofcontents",
            label + part["title"] + (f" / {part['authors']}" if part.get("authors") else ""))
    for d in g.additional_descriptions(pub):
        if d["type"]["id"] != "table-of-contents":
            add("dc.description", plain(d["description"]))
    if pub.get("revised"):
        add("dc.description", f"Revised {pub['revised']}.")
    if pub.get("order_url"):
        add("dc.description", f"Print copies: {pub['order_url']}")
    if (pub.get("notes") or {}).get("statemap"):
        f = g.STATEMAP_FUNDING
        add("dc.description.sponsorship", f"{f['funder']['name']}, {f['award']['title']['en']}")

    add("dc.format.extent", pub.get("physical"))
    if pub.get("scale"):
        add("dc.format.extent", f"Scale 1:{pub['scale']:,}" if isinstance(pub["scale"], int) else f"Scale {pub['scale']}")
    counties = pub.get("counties") or []
    topic_titles = [t["title"] for t in g.TOPICS if t["slug"] in g.topics_for(pub)]
    add("dc.subject", *(x["subject"] for x in g.subjects_for(s["name"], counties, topic_titles)))
    add("dc.coverage.spatial", *(f"{c} County (N.M.)" for c in counties))
    add("dc.coverage.spatial", *(f"{q} quadrangle (N.M.)" for q in pub.get("quadrangles") or []))
    add("nmbgmr.series", s["cf_series"])
    add("nmbgmr.county", *counties)
    fp = pub.get("footprint")
    if fp:  # WKT, for a map view later; DSpace stores it as text
        add("dcterms.spatial", g.to_wkt(g.rings_to_polygons(fp["rings"])))

    rights = g.BUREAU_RIGHTS
    add("dc.rights", rights["title"]["en"], rights["description"]["en"])
    add("dc.rights.uri", rights["link"])
    return md


def as_rest(md):
    return {k: [{"value": v, "language": None, "authority": None, "confidence": -1, "place": i}
                for i, v in enumerate(vals)] for k, vals in md.items()}


def first(meta, field):
    vals = (meta or {}).get(field) or []
    return vals[0]["value"] if vals else None


def own_files(pub):
    """Drop files of a sibling volume. GeoInfo's page for a lettered volume can list the other
    volumes' files: Open-file Report 444H's lists ofr_444a.pdf to ofr_444e.pdf. A file named
    for the same number with another letter isn't this volume's."""
    m = re.fullmatch(r"(\d+)([A-Za-z])", str(pub.get("number") or ""))
    if not m:
        return pub.get("files") or []
    other = re.compile(rf"(?<!\d){m.group(1)}([a-z])(?![a-z])")
    keep = []
    for f in pub.get("files") or []:
        hit = other.search(file_name(f["url"]).lower())
        if hit and hit.group(1) != m.group(2).lower():
            continue
        keep.append(f)
    return keep


def file_name(url):
    return urllib.parse.unquote(os.path.basename(urllib.parse.urlparse(url).path)) or "file"


# --------------------------------------------------------------------------- DSpace REST


class DSpaceError(RuntimeError):
    pass


def multipart(parts):
    """parts: [(name, filename or None, content type or None, bytes)] -> (body, content type)."""
    boundary = uuid.uuid4().hex
    out = []
    for name, filename, ctype, data in parts:
        disp = f'form-data; name="{name}"' + (f'; filename="{filename.replace(chr(34), "")}"' if filename else "")
        out.append(f"--{boundary}\r\nContent-Disposition: {disp}\r\n".encode())
        if ctype:
            out.append(f"Content-Type: {ctype}\r\n".encode())
        out.append(b"\r\n" + data + b"\r\n")
    out.append(f"--{boundary}--\r\n".encode())
    return b"".join(out), f"multipart/form-data; boundary={boundary}"


class DSpace:
    """DSpace 7+ REST: password login, CSRF token (DSPACE-XSRF-TOKEN header, echoed back as
    X-XSRF-TOKEN plus the DSPACE-XSRF-COOKIE cookie; it changes at login), Bearer token."""

    def __init__(self, base, email, password):
        base = base.rstrip("/")
        self.ui = base[:-len("/server")] if base.endswith("/server") else base
        self.api = self.ui + "/server/api"
        self.email, self.password = email, password
        self.csrf = None
        self.token = None
        self.fields = None

    def request(self, method, path, *, params=None, body=None, json_body=None, content_type=None,
                accept="application/json", _retry=True):
        url = path if path.startswith("http") else self.api + path
        if params:
            url += ("&" if "?" in url else "?") + urllib.parse.urlencode(params)
        if json_body is not None:
            body, content_type = json.dumps(json_body).encode(), "application/json"
        headers = {"User-Agent": USER_AGENT, "Accept": accept}
        if content_type:
            headers["Content-Type"] = content_type
        if self.csrf:
            headers["X-XSRF-TOKEN"] = self.csrf
            headers["Cookie"] = f"DSPACE-XSRF-COOKIE={self.csrf}"
        if self.token:
            headers["Authorization"] = self.token
        req = urllib.request.Request(url, data=body, method=method, headers=headers)
        for attempt in range(4):
            try:
                with urllib.request.urlopen(req, timeout=900) as resp:
                    self._note_csrf(resp.headers)
                    return resp.status, resp.headers, resp.read()
            except urllib.error.HTTPError as e:
                self._note_csrf(e.headers)
                detail = e.read().decode("utf-8", "replace")[:500]
                if e.code in (401, 403) and _retry and self.password and path != "/authn/login":
                    # Expired login (the JWT lasts 30 minutes) or a rotated CSRF token.
                    self.login()
                    return self.request(method, path, params=params, body=body, content_type=content_type,
                                        accept=accept, _retry=False)
                if e.code in (502, 503, 504) and method == "GET" and attempt < 3:
                    time.sleep(5 * 2 ** attempt)
                    continue
                raise DSpaceError(f"{method} {url}: HTTP {e.code} {detail}") from None
            except (urllib.error.URLError, OSError) as e:
                if method != "GET" or attempt == 3:
                    raise DSpaceError(f"{method} {url}: {e}") from None
                time.sleep(5 * 2 ** attempt)
        raise DSpaceError(f"{method} {url}: gave up")

    def _note_csrf(self, headers):
        token = headers.get("DSPACE-XSRF-TOKEN") if headers else None
        if token:
            self.csrf = token

    def get(self, path, **params):
        status, _, data = self.request("GET", path, params=params or None)
        return json.loads(data) if status == 200 and data else None

    def post(self, path, payload, **params):
        _, _, data = self.request("POST", path, params=params or None, json_body=payload)
        return json.loads(data) if data else None

    def login(self):
        self.token = None
        self.request("GET", "/authn/status")  # issues the CSRF token
        body = urllib.parse.urlencode({"user": self.email, "password": self.password}).encode()
        _, headers, _ = self.request("POST", "/authn/login", body=body,
                                     content_type="application/x-www-form-urlencoded")
        self.token = headers.get("Authorization")
        if not self.token:
            raise DSpaceError("login returned no token")
        status = self.get("/authn/status")
        if not (status or {}).get("authenticated"):
            raise DSpaceError(f"not logged in as {self.email}")

    def paged(self, path, key, **params):
        page = 0
        while True:
            data = self.get(path, page=page, size=100, **params) or {}
            yield from (data.get("_embedded") or {}).get(key) or []
            info = data.get("page") or {}
            page += 1
            if page >= info.get("totalPages", 0):
                return

    # -- registry

    def ensure_nmbgmr_schema(self):
        """Create the nmbgmr schema and its fields if this DSpace doesn't have them yet."""
        schema = next((x for x in self.paged("/core/metadataschemas", "metadataschemas")
                       if x.get("prefix") == NMBGMR_SCHEMA["prefix"]), None)
        if schema is None:
            schema = self.post("/core/metadataschemas", NMBGMR_SCHEMA)
            print(f"+ metadata schema {NMBGMR_SCHEMA['prefix']}")
        have = {f["element"] for f in self.paged("/core/metadatafields/search/bySchema", "metadatafields",
                                                  schema=NMBGMR_SCHEMA["prefix"]) if not f.get("qualifier")}
        for element, note in NMBGMR_FIELDS.items():
            if element not in have:
                self.post("/core/metadatafields", {"element": element, "qualifier": None, "scopeNote": note},
                          schemaId=schema["id"])
                print(f"+ metadata field {NMBGMR_SCHEMA['prefix']}.{element}")
        self.fields = None  # re-read the registry

    def known_fields(self):
        if self.fields is None:
            self.fields = set()
            for schema in {f.split(".")[0] for f in MANAGED}:
                for f in self.paged("/core/metadatafields/search/bySchema", "metadatafields", schema=schema):
                    self.fields.add(".".join(x for x in (schema, f["element"], f.get("qualifier")) if x))
        return self.fields

    def drop_unknown(self, md, warned=set()):  # noqa: B006 - warn once per field per run
        known = self.known_fields()
        for field in [f for f in md if f not in known]:
            if field not in warned:
                print(f"    ! {field} isn't in this DSpace's metadata registry; left out")
                warned.add(field)
            del md[field]
        return md

    # -- communities and collections

    def find_or_create(self, kind, name, parent, abstract, intro):
        """kind: "communities" or "collections"; parent: community uuid or None (top level)."""
        if parent is None:
            existing = self.paged("/core/communities/search/top", "communities")
        else:
            existing = self.paged(f"/core/communities/{parent}/{'subcommunities' if kind == 'communities' else 'collections'}",
                                  "subcommunities" if kind == "communities" else "collections")
        for obj in existing:
            if obj.get("name") == name:
                return obj, False
        md = as_rest({"dc.title": [name], "dc.description.abstract": [abstract], "dc.description": [intro]})
        params = {"parent": parent} if parent else {}
        return self.post(f"/core/{kind}", {"name": name, "metadata": md}, **params), True

    def ensure_logo(self, kind, obj, png):
        status, _, data = self.request("GET", f"/core/{kind}/{obj['uuid']}/logo")
        if status == 200 and data:
            return False
        body, ctype = multipart([("file", "logo.png", "image/png", png)])
        self.request("POST", f"/core/{kind}/{obj['uuid']}/logo", body=body, content_type=ctype)
        return True

    # -- items

    def imported(self, scope):
        """GeoInfo URL -> item, for every item under the community `scope`."""
        out = {}
        page = 0
        while True:
            # Search results are one level further down than other lists:
            # _embedded.searchResult._embedded.objects, with the paging in searchResult.page.
            data = self.get("/discover/search/objects", dsoType="ITEM", scope=scope, page=page, size=100) or {}
            result = (data.get("_embedded") or {}).get("searchResult") or {}
            for r in (result.get("_embedded") or {}).get("objects") or []:
                item = (r.get("_embedded") or {}).get("indexableObject") or {}
                for v in (item.get("metadata") or {}).get("dc.identifier.other") or []:
                    out.setdefault(v["value"], item)
            page += 1
            if page >= (result.get("page") or {}).get("totalPages", 0):
                return out

    def create_item(self, collection, md):
        body = {"name": md["dc.title"][0], "metadata": as_rest(md), "inArchive": True,
                "discoverable": True, "withdrawn": False, "type": "item"}
        return self.post("/core/items", body, owningCollection=collection)

    def update_item(self, item, md):
        current = self.get(f"/core/items/{item['uuid']}")
        keep = {k: v for k, v in current["metadata"].items() if k not in MANAGED}
        body = {"id": current["id"], "uuid": current["uuid"], "name": md["dc.title"][0], "type": "item",
                "inArchive": current["inArchive"], "discoverable": current["discoverable"],
                "withdrawn": current["withdrawn"], "metadata": {**keep, **as_rest(md)}}
        self.request("PUT", f"/core/items/{item['uuid']}", json_body=body)

    def bundles(self, item_uuid):
        return {b["name"]: b for b in self.paged(f"/core/items/{item_uuid}/bundles", "bundles")}

    def bundle(self, item_uuid, name, have=None):
        have = self.bundles(item_uuid) if have is None else have
        return have.get(name) or self.post(f"/core/items/{item_uuid}/bundles", {"name": name, "metadata": {}})

    def bitstreams(self, bundle):
        return list(self.paged(f"/core/bundles/{bundle['uuid']}/bitstreams", "bitstreams"))

    def upload(self, bundle, name, content, description=None):
        props = {"name": name, "metadata": as_rest({"dc.description": [description]} if description else {})}
        body, ctype = multipart([("file", name, "application/octet-stream", content),
                                 ("properties", None, "application/json", json.dumps(props).encode())])
        _, _, data = self.request("POST", f"/core/bundles/{bundle['uuid']}/bitstreams", body=body,
                                  content_type=ctype)
        return json.loads(data)

    def map_to(self, item_uuid, collection_uuids):
        have = {c["uuid"] for c in self.paged(f"/core/items/{item_uuid}/mappedCollections", "mappedCollections")}
        new = [c for c in collection_uuids if c not in have]
        if new:
            body = "\n".join(f"{self.api}/core/collections/{c}" for c in new).encode()
            self.request("POST", f"/core/items/{item_uuid}/mappedCollections", body=body,
                         content_type="text/uri-list")
        return new


# --------------------------------------------------------------------------- seeding


def logo(slug):
    try:
        return g.download(f"{RAW}community_logos/{slug}.png")
    except Exception as e:  # noqa: BLE001 - a missing logo isn't worth stopping for
        print(f"  ! logo {slug}: {e}")
        return None


def ensure_structure(ds):
    """Create what's missing. Returns (top community, {series: collection uuid},
    {topic slug: collection uuid})."""
    def make(kind, name, parent, abstract, intro, logo_slug=None):
        obj, created = ds.find_or_create(kind, name, parent, abstract, intro)
        print(f"{kind[:-1] if kind == 'collections' else 'community'} {name}: {'created' if created else 'exists'}")
        png = logo(logo_slug) if logo_slug else None
        if png and ds.ensure_logo(kind, obj, png):
            print("    logo added")
        return obj

    top = make("communities", TOP["name"], None, TOP["abstract"], TOP["intro"], TOP["logo"])
    series = {}
    for name, about, keys in groups():
        sub = make("communities", name, top["uuid"], about, f"<p>{html.escape(about)}</p>")
        for key in keys:
            col = make("collections", collection_name(key), sub["uuid"],
                       f"{g.plural(key)} of the {g.PUBLISHER}.",
                       f"<p>{html.escape(g.plural(key))} of the {html.escape(g.PUBLISHER)}, from "
                       f"<a href=\"{g.GEOINFO}/publications/\">GeoInfo</a>.</p>")
            series[key] = col["uuid"]
    topics_comm = make("communities", TOPICS_COMMUNITY["name"], top["uuid"],
                       TOPICS_COMMUNITY["abstract"], TOPICS_COMMUNITY["intro"])
    topics = {}
    for t in g.TOPICS:
        intro = re.match(r"(?s)\s*(<p>.*?</p>)", t["page"])
        col = make("collections", t["title"], topics_comm["uuid"], t["description"],
                   intro.group(1) if intro else f"<p>{html.escape(t['description'])}</p>", t["slug"])
        topics[t["slug"]] = col["uuid"]
    return top, series, topics


def topic_collections(pub_or_item, topics):
    if "series" in pub_or_item:
        slugs = g.topics_for(pub_or_item)
    else:
        m = pub_or_item.get("metadata") or {}
        slugs = topics_for_text(first(m, "dc.title"), first(m, "dc.description.abstract"))
    return [topics[s] for s in slugs if s in topics]


def upload_files(ds, item_uuid, files, cover, args):
    have = ds.bundles(item_uuid)
    original = ds.bundle(item_uuid, "ORIGINAL", have)
    names = {b["name"] for b in ds.bitstreams(original)}
    uploaded = []
    for f in files:
        name = file_name(f["url"])
        if name in names:
            continue
        try:
            content = g.download(f["url"])
        except Exception as e:  # noqa: BLE001
            print(f"    ! {name}: download failed: {e}")
            continue
        if len(content) > args.max_file_mb * 1024 * 1024:
            print(f"    ! {name}: {len(content) / 2**20:.0f} MB, over --max-file-mb; skipped")
            continue
        ds.upload(original, name, content, f.get("description"))
        names.add(name)
        uploaded.append(name)
    if cover and names:
        thumbs = ds.bundle(item_uuid, "THUMBNAIL", have)
        if not ds.bitstreams(thumbs):
            # DSpace takes "<first ORIGINAL file name>.<ext>" in THUMBNAIL as the thumbnail.
            main = (uploaded or sorted(names))[0]
            ext = os.path.splitext(urllib.parse.urlparse(cover).path)[1].lower() or ".jpg"
            try:
                ds.upload(thumbs, main + ext, g.download(cover), "Cover, from GeoInfo")
                uploaded.append("cover")
            except Exception as e:  # noqa: BLE001
                print(f"    ! cover: {e}")
    return uploaded


def import_one(ds, index, cols, topics, key, number, args):
    """'created' | 'updated' | 'skipped' | 'failed'."""
    label = f"{g.SERIES[key]['name']} {number}"
    try:
        url = g.pub_url(key, number)
    except KeyError:
        print(f"! {label}: not in the GeoInfo list")
        return "failed"
    existing = index.get(url) if index is not None else None
    if existing and not args.update and args.no_files:
        print(f"= {label}: already imported")
        return "skipped"
    if existing and not args.update:
        original = ds.bundles(existing["uuid"]).get("ORIGINAL")
        if original and ds.bitstreams(original):
            mapped = ds.map_to(existing["uuid"], topic_collections(existing, topics))
            print(f"= {label}: already imported" + (f" (+{len(mapped)} topic)" if mapped else ""))
            return "skipped"
    try:
        pub = g.fetch_publication(key, number)
    except Exception as e:  # noqa: BLE001
        print(f"! {label}: could not read GeoInfo page: {e}")
        return "failed"
    md = to_dspace(pub)
    files = [] if args.no_files else g.pick_files(dict(pub, files=own_files(pub)), args.max_file_mb, args.max_files)
    cover = None if args.no_files else pub.get("cover")

    if args.dry_run:
        print(f"- {label:24} {(md.get('dc.date.issued') or ['????'])[0]:5} {md['dc.title'][0][:70]}")
        for field, vals in md.items():
            if field not in ("dc.title", "dc.rights"):
                shown = [v if len(v) < 100 else v[:97] + "..." for v in vals]
                print(f"    {field}: {' | '.join(shown)}")
        print(f"    files: {[file_name(f['url']) for f in files]} | cover: {cover}")
        print(f"    topics: {', '.join(g.topics_for(pub)) or '-'}")
        return "created"

    ds.drop_unknown(md)
    try:
        if existing:
            uid = existing["uuid"]
            if args.update:
                ds.update_item(existing, md)
            result = "updated"
        else:
            item = ds.create_item(cols[key], md)
            uid = item["uuid"]
            index[url] = item
            result = "created"
        added = upload_files(ds, uid, files, cover, args) if files else []
        mapped = ds.map_to(uid, topic_collections(pub, topics))
    except DSpaceError as e:
        print(f"! {label}: {e}")
        return "failed"
    sign = "+" if result == "created" else "~"
    print(f"{sign} {label} -> {ds.ui}/items/{uid}  ({len(added)} files"
          + (f", {len(mapped)} topics" if mapped else "") + ")")
    return result


def main():
    ap = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    ap.add_argument("--series", default=DEFAULT_SERIES, help="comma-separated GeoInfo series")
    ap.add_argument("--count", type=int, default=10, help="publications to sample per series (10000: all)")
    ap.add_argument("--numbers", help="specific numbers instead of a sample (needs a single --series)")
    ap.add_argument("--update", action="store_true",
                    help="rewrite the managed metadata of items imported earlier")
    ap.add_argument("--no-files", action="store_true", help="metadata only")
    ap.add_argument("--max-file-mb", type=int, default=250, help="skip larger files")
    ap.add_argument("--max-files", type=int, default=5, help="files per publication")
    ap.add_argument("--structure-only", action="store_true",
                    help="create the communities and collections, and map imported items into topics")
    ap.add_argument("--dry-run", action="store_true", help="print the metadata; write nothing (no DSpace needed)")
    args = ap.parse_args()

    load_geoinfo()
    series = [s.strip() for s in args.series.split(",") if s.strip()]
    unknown = [s for s in series if s not in g.SERIES]
    if unknown:
        sys.exit(f"Unknown series {unknown}; choose from {', '.join(g.SERIES)}")
    if args.numbers and len(series) != 1:
        sys.exit("--numbers needs exactly one --series")

    ds = index = cols = topics = None
    if not args.dry_run:
        base, email, password = (os.environ.get(k) for k in ("DSPACE_URL", "DSPACE_EMAIL", "DSPACE_PASSWORD"))
        if not (base and email and password):
            sys.exit("Set DSPACE_URL, DSPACE_EMAIL and DSPACE_PASSWORD (an administrator), or use --dry-run.")
        ds = DSpace(base, email, password)
        ds.login()
        print(f"Logged in to {ds.api} as {email}")
        ds.ensure_nmbgmr_schema()
        top, cols, topics = ensure_structure(ds)
        index = ds.imported(top["uuid"])
        print(f"{len(index)} items imported earlier")
        if args.structure_only:
            for item in index.values():
                mapped = ds.map_to(item["uuid"], topic_collections(item, topics))
                if mapped:
                    print(f"+ {item.get('name', '')[:80]} -> {len(mapped)} topics")
            return

    totals = {}
    for key in series:
        if args.numbers:
            picked = [n.strip() for n in args.numbers.split(",") if n.strip()]
        else:
            print(f"Listing {g.plural(key)} on GeoInfo...", file=sys.stderr)
            numbers = g.list_numbers(key, quiet=True)
            picked = g.sample(numbers, args.count)
            print(f"{len(numbers)} {g.plural(key)}; sampled {len(picked)}: {', '.join(picked)}", file=sys.stderr)
        for number in picked:
            r = import_one(ds, index, cols, topics, key, number, args)
            totals[r] = totals.get(r, 0) + 1
    verb = "previewed" if args.dry_run else "created"
    print(f"\ndone: {totals.get('created', 0)} {verb}, {totals.get('updated', 0)} updated, "
          f"{totals.get('skipped', 0)} already imported, {totals.get('failed', 0)} failed")
    if not args.dry_run and totals.get("created", 0) + totals.get("updated", 0):
        print("Thumbnails and full-text search follow within the hour. To make them now:\n"
              "  kubectl -n dspace exec deploy/dspace-backend -c jobs -- /dspace/bin/dspace filter-media")


if __name__ == "__main__":
    main()
