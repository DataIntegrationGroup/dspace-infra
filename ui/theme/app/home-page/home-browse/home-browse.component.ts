import {
  AsyncPipe,
  DecimalPipe,
} from '@angular/common';
import {
  Component,
  OnInit,
} from '@angular/core';
import { RouterLink } from '@angular/router';
import { DSONameService } from '@dspace/core/breadcrumbs/dso-name.service';
import { CollectionDataService } from '@dspace/core/data/collection-data.service';
import { CommunityDataService } from '@dspace/core/data/community-data.service';
import { Bitstream } from '@dspace/core/shared/bitstream.model';
import { Collection } from '@dspace/core/shared/collection.model';
import { Community } from '@dspace/core/shared/community.model';
import { followLink } from '@dspace/core/shared/follow-link-config.model';
import { getFirstCompletedRemoteData } from '@dspace/core/shared/operators';
import {
  Observable,
  of,
} from 'rxjs';
import {
  map,
  shareReplay,
  switchMap,
} from 'rxjs/operators';

/** A card on the home page: a series (community) or a topic (collection) */
export interface BrowseCard {
  id: string;
  route: string[];
  name: string;
  description: string;
  count: number;
  logo?: Observable<string>;
}

/** What the "Browse by series" and "Explore by topic" columns show */
export interface HomeBrowse {
  series: BrowseCard[];
  topics: BrowseCard[];
}

/** Sub-community of the top community that holds the topic collections (scripts/seed_dspace.py) */
export const TOPICS_COMMUNITY_NAME = 'Topics';

/**
 * The repository's structure as cards for the home page.
 *
 * GeoInfo is one top-level community (the Bureau) with sub-communities by kind of publication
 * ("Reports and Bulletins", "Geologic and Resource Maps"…), each holding a collection per
 * series, and a "Topics" sub-community whose collections are the subject areas. So:
 *
 *  - series: the sub-communities of the only top-level community, except Topics; or the
 *    top-level communities themselves when there are several.
 *  - topics: the collections of the Topics sub-community, with their logos.
 */
@Component({
  selector: 'ds-nm-home-browse',
  templateUrl: './home-browse.component.html',
  styleUrls: ['./home-browse.component.scss'],
  imports: [
    AsyncPipe,
    DecimalPipe,
    RouterLink,
  ],
})
export class HomeBrowseComponent implements OnInit {
  browse$: Observable<HomeBrowse | null>;

  constructor(
    private communityService: CommunityDataService,
    private collectionService: CollectionDataService,
    public dsoNameService: DSONameService,
  ) {}

  ngOnInit(): void {
    this.browse$ = this.communityService.findTop({ elementsPerPage: 50 }).pipe(
      getFirstCompletedRemoteData(),
      switchMap((topRD) => {
        if (!topRD.hasSucceeded) {
          return of(null);
        }
        const top = topRD.payload.page;
        if (top.length !== 1) {
          return of({ series: top.map((c) => this.communityCard(c)), topics: [] });
        }
        return this.communityService.findByParent(top[0].id, { elementsPerPage: 50 }).pipe(
          getFirstCompletedRemoteData(),
          switchMap((subRD) => {
            const subs = subRD.hasSucceeded ? subRD.payload.page : [];
            const topics = subs.find((c) => this.dsoNameService.getName(c) === TOPICS_COMMUNITY_NAME);
            const series = subs.filter((c) => c !== topics).map((c) => this.communityCard(c));
            // Only the top community and nothing under it yet: show the community itself
            const cards = series.length > 0 ? series : top.map((c) => this.communityCard(c));
            if (!topics) {
              return of({ series: cards, topics: [] });
            }
            return this.collectionService.findByParent(topics.id, { elementsPerPage: 50 }, followLink('logo')).pipe(
              getFirstCompletedRemoteData(),
              map((colRD) => ({
                series: cards,
                topics: colRD.hasSucceeded ? colRD.payload.page.map((c) => this.collectionCard(c)) : [],
              })),
            );
          }),
        );
      }),
      shareReplay({ bufferSize: 1, refCount: true }),
    );
  }

  private communityCard(c: Community): BrowseCard {
    return {
      id: c.id,
      route: ['/communities', c.id],
      name: this.dsoNameService.getName(c),
      description: c.firstMetadataValue('dc.description.abstract'),
      count: c.archivedItemsCount,
    };
  }

  private collectionCard(c: Collection): BrowseCard {
    return {
      id: c.id,
      route: ['/collections', c.id],
      name: this.dsoNameService.getName(c),
      description: c.firstMetadataValue('dc.description.abstract'),
      count: c.archivedItemsCount,
      logo: c.logo?.pipe(
        getFirstCompletedRemoteData(),
        map((rd) => (rd.hasSucceeded ? (rd.payload as Bitstream)?._links?.content?.href : undefined)),
      ),
    };
  }
}
