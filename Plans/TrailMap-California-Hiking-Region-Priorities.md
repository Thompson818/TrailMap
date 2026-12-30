# TrailMap California hiking-region priorities

**Status:** v0 planning inventory for scaling the offline map database. It is not yet a set of approved build configs.  
**Machine-readable companion:** [`data-pipeline/inventory/california-region-candidates.json`](../data-pipeline/inventory/california-region-candidates.json) — 42 ranked candidates, PAD-US selectors, object references, planning envelopes, forest matrix, fixtures, and coverage rules.

## Executive recommendation

Build California coverage in waves rather than trying to convert every administrative unit at once:

1. **Wave 1 — Sierra core, Tahoe, desert southwest, and Southern California mountain access:** Yosemite, Sequoia–Kings Canyon, John Muir Wilderness, Lake Tahoe/Desolation expansion, Joshua Tree, Angeles, San Bernardino/San Gorgonio, and Mammoth/Ansel Adams.
2. **Wave 2 — high-use coastal/Bay Area/northern and remaining Sierra cores:** Point Reyes, Marin/Tam, Big Sur/Ventana, Redwood, Lassen, Emigrant, Golden Trout, Mount Shasta/Castle Crags, San Jacinto, and Santa Monica Mountains.
3. **Wave 3 — large but more seasonal or diffuse destinations plus important state-park/backpacking regions:** Death Valley, Mount Diablo/East Bay, Santa Cruz Mountains, Pinnacles, Lost Coast, Trinity Alps, Carson-Iceberg/Mokelumne, Hoover, Anza-Borrego, San Diego mountains, Humboldt Redwoods, and Sespe.
4. **Wave 4 — lower-demand/completeness candidates:** remaining Los Padres and Klamath wilderness complexes, Channel Islands, Mojave, Kaiser/Dinkey, Calaveras, Domeland/Kiavah, Smith River, then low-demand full-forest backfill.

The existing Tahoe/Desolation pack is not discarded. Treat rank 4 as an **expansion and footprint correction** of the current coverage, not a fresh unrelated region.

## How the ranking was produced

The score is a **0–100 ordinal planning score**, not a precise measurement of trail use. Inputs were not commensurate — NPS counts park entries, California State Parks counts paid/free day use and camping, and USFS NVUM counts whole forests on rotating survey years — so the score is a judgment calibrated against:

- **Measured visitation/popularity:** NPS calendar-2024 recreation visits, California State Parks FY2022/23 attendance, and the USFS Region 5 NVUM round summarized in the source report.
- **Hiking/backpacking intensity:** whether visitors primarily hike or backpack, versus drive, sightsee, swim, use OHVs, or pass through.
- **Backcountry demand signals:** permit quotas/lotteries, iconic overnight routes, long-trail crossings, and the practical need for offline navigation.
- **Overlap-aware judgment:** high-use portions of a broader forest are credited to the specific hiking region first rather than double-counted as a separate full forest.

Important caveats:

- Golden Gate NRA's 17.2M visits do not make every acre a backcountry priority; much of that use is urban sightseeing. Conversely, remote wilderness areas can be high-priority for offline maps despite low total visitation.
- Sonoma Coast State Park was the highest-attended state park in the FY2022/23 report, but much of that is beach/roadside recreation. It is a later coastal day-use candidate, not a top backpacking candidate.
- Mount San Jacinto's state-park attendance is inflated relative to trail use by tram access, but the surrounding San Jacinto complex is still a major hiking/PCT destination.
- USFS NVUM numbers are older forest-wide estimates, not current wilderness-specific counts. Use them as screening evidence only.

Sources used for the first pass:

- [NPS Annual Park Ranking Report, 2024](https://irma.nps.gov/Stats/MvcReportViewer.aspx?RptYear=2024&_m=Remote&_r=%2FIRMA+Prod%2FSTATS%2FNational+Reports%2FAnnual+Park+Ranking+Report+%281979+-+Last+Calendar+Year%29)
- [NPS visitor-use statistics portal](https://www.nps.gov/subjects/socialscience/visitor-use-statistics-dashboard.htm)
- [Yosemite John Muir Trail permit demand](https://www.nps.gov/yose/planyourvisit/jmt.htm) and [Yosemite wilderness-permit statistics](https://www.nps.gov/yose/planyourvisit/wpstats.htm)
- [USFS Recreation Visitor/NVUM dashboard](https://www.fs.usda.gov/science-technology/data-tools-products/dashboards/recreation-visitor) and [Region 5 NVUM master report](https://apps.fs.usda.gov/nvum/results/ReportCache/2015_R05_Master_Report.pdf)
- [California State Parks statistical report page](https://www.parks.ca.gov/?page_id=23308) and [FY2022/23 statistical report PDF](https://demo2.parks.ca.gov/pages/795/files/Official%202022-23%20STAT%20REPORT.pdf)
- PAD-US manager/designation polygons through the ArcGIS service already identified in the project architecture.

Before committing real build order, refresh this table with current permit-sales data, recreation.gov availability, agency trail counters where published, and any licensed/approved commercial popularity data available to the project.

## Boundary definition contract

The inventory uses this contract for every candidate:

1. **Bounds are envelopes only.** Values are `[west, south, east, north]` in WGS84 longitude/latitude degrees. A bbox is useful for indexing, extraction, and estimating; it is **not** the legal or advertised coverage geometry.
2. **Authoritative starting geometry:** use the exact PAD-US selector union stored in the JSON candidate file. Before build, materialize a version-controlled GeoJSON ROI. Verify PAD-US against agency sources where precision matters; PAD-US can contain generalized or overlapping representations.
3. **Glacier-style usable footprint:** combine the authoritative ROI with verified gateway/access corridors, apply a metric buffer (normally **5 km**), and advertise the resulting valid MultiPolygon as `footprint`. The rectangular `coverage` value is only its acquisition/framing envelope. Add any further source-processing margin without advertising it as a separate shape.
4. **Gateways are part of coverage.** A wilderness polygon alone is insufficient when the useful trailhead is outside it. Each wave must explicitly add or reject named gateway corridors. The JSON includes starter fixtures for that review.
5. **Resolve overlaps once.** When a specific wilderness/state-park/NPS candidate overlaps a broad forest candidate, assign overlapping advertised coverage to the more specific pack first. Later forest backfill is `forest minus already-shipped specialized footprints`, not duplicate coverage.
6. **State lines do not clip continuous hiking geography.** Death Valley, Hoover, Tahoe, Toiyabe, Klamath, Six Rivers and similar units can cross state lines. Keep continuous access where useful, while keeping this a California-led inventory.
7. **Huge units need measurement before full-unit downloads.** Death Valley, Anza-Borrego, Mojave, Los Padres, and broad national forests may need corridor or subregion slices even though their parent inventory boundary is the full authoritative unit.
8. **Follow the existing release gate.** Every promoted region must satisfy the footprint/edge/terrain requirements in `data-pipeline/README.md` and the coverage contract in `Plans/TrailMap-Map-Architecture-and-Label-Handoff.md`.

## Ranked candidate inventory

| Rank | Candidate | Score | Wave | Planning envelope `[W,S,E,N]` | Popularity evidence |
| ---: | --- | ---: | ---: | --- | --- |
| 1 | Yosemite National Park | 98 | 1 | `[-119.8862, 37.4922, -119.1995, 38.1865]` | 4,121,807 NPS recreation visits in 2024; very high wilderness/Half Dome/JMT permit demand |
| 2 | Sequoia–Kings Canyon National Parks | 95 | 1 | `[-118.9832, 36.2914, -118.2348, 37.2376]` | 1,309,573 Sequoia + 699,389 Kings Canyon NPS recreation visits in 2024; JMT/High Sierra demand |
| 3 | John Muir Wilderness / Eastern Sierra | 93 | 1 | `[-119.1318, 36.4633, -118.0965, 37.6135]` | Core JMT/PCT backcountry; Inyo NF recorded about 5.495M national forest visits in the USFS NVUM round cited in planning sources |
| 4 | Lake Tahoe / Desolation / West Shore | 91 | 1 | `[-120.4500, 38.6900, -119.9000, 39.3100]` | Lake Tahoe Basin Management Unit recorded about 9.402M forest visits in the cited USFS NVUM round; Desolation has day-use and overnight quotas |
| 5 | Joshua Tree National Park | 87 | 1 | `[-116.4581, 33.6703, -115.2622, 34.1294]` | 2,991,874 NPS recreation visits in 2024; strong winter hiking and backpacking use |
| 6 | Angeles National Forest / San Gabriel Mountains | 86 | 1 | `[-118.7977, 34.1396, -117.5915, 34.7527]` | Angeles NF recorded about 4.376M national forest visits in the cited USFS NVUM round; major Los Angeles hiking access |
| 7 | San Bernardino National Forest / San Gorgonio | 84 | 1 | `[-117.6566, 33.4994, -116.3189, 34.3835]` | San Bernardino NF recorded about 2.221M national forest visits in the cited USFS NVUM round; San Gorgonio is a high-demand summit/backpacking area |
| 8 | Mammoth Lakes / Ansel Adams Wilderness | 83 | 1 | `[-119.4437, 37.3112, -118.9452, 37.9432]` | Ansel Adams/Devils Postpile is a core Eastern Sierra backpacking destination within the high-use Inyo/Sierra corridor |
| 9 | Point Reyes National Seashore | 80 | 2 | `[-123.0286, 37.9001, -122.6983, 38.2447]` | 2,371,800 NPS recreation visits in 2024; strong Bay Area day hiking and limited backcountry camps |
| 10 | Marin / Muir Woods / Mount Tamalpais | 79 | 2 | `[-122.9264, 37.4338, -122.2858, 38.2104]` | Golden Gate NRA had 17,187,508 NPS recreation visits in 2024; Mount Tamalpais SP had 256,392 FY2022/23 visits and dense trail use |
| 11 | Big Sur / Ventana Wilderness | 77 | 2 | `[-121.8610, 35.9608, -121.2766, 36.4206]` | Big Sur state parks and Ventana form California’s best-known coastal-backcountry complex; Pfeiffer Big Sur SP had 381,836 FY2022/23 visits |
| 12 | Redwood National and State Parks | 74 | 2 | `[-124.1551, 41.0808, -123.8488, 41.8405]` | 622,883 NPS recreation visits in 2024; co-managed redwood park complex is a major hiking destination |
| 13 | Lassen Volcanic National Park | 72 | 2 | `[-121.6153, 40.3445, -121.2468, 40.5850]` | 357,651 NPS recreation visits in 2024 after fire closures; pre-closure years were often around 500,000 |
| 14 | Emigrant Wilderness / Stanislaus Core | 70 | 2 | `[-119.9185, 38.0264, -119.5964, 38.3219]` | Major Sierra backpacking destination north of Yosemite; Stanislaus NF is a high-use forest in USFS NVUM |
| 15 | Golden Trout Wilderness / Southern Sierra | 68 | 2 | `[-118.6810, 36.1250, -118.0374, 36.4911]` | Large, well-known southern Sierra backpacking area linking Sequoia/Inyo access points |
| 16 | Mount Shasta / Castle Crags | 67 | 2 | `[-122.4487, 41.1453, -122.1164, 41.4935]` | Mount Shasta and Castle Crags are major northern California mountain hiking/climbing destinations; Castle Crags SP had 76,087 FY2022/23 visits |
| 17 | Mount San Jacinto / Santa Rosa Mountains | 66 | 2 | `[-116.8412, 33.4260, -116.0954, 33.9237]` | Mount San Jacinto SP had 2,286,854 FY2022/23 visits, largely tram-mediated; strong summit, PCT and backpacking use |
| 18 | Santa Monica Mountains / Malibu Creek / Point Mugu | 65 | 2 | `[-119.0798, 34.0082, -118.3792, 34.2160]` | Santa Monica Mountains NRA had 639,745 NPS recreation visits in 2024; adjacent Point Mugu SP alone had 1,138,127 FY2022/23 state visits |
| 19 | Death Valley National Park | 64 | 3 | `[-118.0010, 35.5910, -116.2765, 37.3495]` | 1,440,484 NPS recreation visits in 2024; hiking demand is real but seasonal and diffuse across a very large park |
| 20 | Mount Diablo / East Bay Hills | 63 | 3 | `[-121.9902, 37.8168, -121.8411, 37.9267]` | Mount Diablo SP had 334,142 FY2022/23 visits and anchors dense East Bay multi-use trail networks |
| 21 | Santa Cruz Mountains Redwoods | 62 | 3 | `[-122.3498, 37.0093, -122.0345, 37.2834]` | Henry Cowell had 810,189 FY2022/23 visits, Big Basin 254,370 during post-fire operations, Castle Rock 164,027; strong regional hiking/backpacking |
| 22 | Pinnacles National Park | 61 | 3 | `[-121.2455, 36.4084, -121.1012, 36.5642]` | 354,076 NPS recreation visits in 2024; compact and high-value for day hiking |
| 23 | Lost Coast / King Range / Sinkyone | 60 | 3 | `[-124.3642, 39.8276, -123.8418, 40.2962]` | Iconic California coastal backpacking route despite relatively low total visitation and difficult access |
| 24 | Trinity Alps Wilderness | 59 | 3 | `[-123.5524, 40.7435, -122.6518, 41.2638]` | Major northern California backpacking destination within Shasta-Trinity/Klamath country |
| 25 | Carson-Iceberg / Mokelumne Wilderness | 58 | 3 | `[-120.2082, 38.3288, -119.5423, 38.7025]` | Important central Sierra/PCT backpacking complex with relatively convenient Highway 4 and Highway 88 access |
| 26 | Hoover Wilderness / Bridgeport | 56 | 3 | `[-119.6315, 37.9288, -119.1511, 38.3195]` | Popular Eastern Sierra backpacking and Yosemite-edge access area |
| 27 | Anza-Borrego Desert State Park | 55 | 3 | `[-116.6216, 32.6251, -115.9855, 33.5437]` | 546,991 FY2022/23 visits; large desert hiking/backpacking area but highly seasonal use |
| 28 | Cuyamaca / Laguna / Pine Creek | 54 | 3 | `[-116.7800, 32.6200, -116.3400, 33.0700]` | Cuyamaca Rancho SP had 428,856 FY2022/23 visits; important San Diego day hiking and PCT corridor |
| 29 | Humboldt Redwoods State Park | 53 | 3 | `[-124.0828, 40.1727, -123.7689, 40.4539]` | 592,814 FY2022/23 visits; very large redwood hiking/camping park |
| 30 | Sespe Wilderness / Southern Los Padres | 52 | 3 | `[-119.3360, 34.4406, -118.7243, 34.7279]` | Best-known Southern Los Padres backcountry area with hot springs and river corridor routes |
| 31 | San Rafael / Dick Smith Wilderness | 51 | 4 | `[-120.1244, 34.5760, -119.3864, 35.0245]` | Large central Los Padres backcountry complex; lower visitation but high backpacker recognition |
| 32 | Marble Mountain / Russian Wilderness | 50 | 4 | `[-123.4429, 41.2575, -122.9003, 41.6963]` | Well-regarded Klamath Mountains backpacking and PCT complex |
| 33 | Channel Islands National Park | 49 | 4 | `[-120.2507, 33.4633, -119.0275, 34.2492]` | 262,581 NPS recreation visits in 2024; high-quality hiking but boat access caps total use |
| 34 | Mojave National Preserve | 48 | 4 | `[-116.1617, 34.7169, -114.9492, 35.5908]` | 424,864 NPS recreation visits in 2024; desert hiking demand is lower and diffuse |
| 35 | Kaiser / Dinkey Lakes Wilderness | 47 | 4 | `[-119.2783, 37.0885, -118.9560, 37.3304]` | Important Sierra National Forest backpacking areas near Fresno but below top Sierra destinations in demand |
| 36 | Calaveras Big Trees State Park | 46 | 4 | `[-120.3215, 38.2341, -120.2117, 38.2927]` | 212,467 FY2022/23 visits; popular but mostly shorter redwood hiking rather than backpacking |
| 37 | Domeland / Kiavah Wilderness | 45 | 4 | `[-118.3241, 35.5086, -117.9517, 36.0319]` | Southern Sierra/Scodie backpacking complex with lower visitation than Golden Trout or the high Sierra |
| 38 | Smith River / Six Rivers National Forest | 44 | 4 | `[-124.0801, 41.5124, -123.6355, 41.9970]` | High-quality redwood/river hiking with lower total visitation than coastal and Sierra priorities; Six Rivers NF recorded about 273k visits in the cited NVUM round |
| 39 | Mendocino National Forest | 42 | 4 | `[-123.1882, 39.0706, -122.1897, 40.1823]` | Mendocino NF recorded about 317k national forest visits in the cited NVUM round; lower hiking demand but large coverage gap |
| 40 | Plumas National Forest | 41 | 4 | `[-121.4726, 39.3681, -120.0431, 40.3198]` | Plumas NF recorded about 403k national forest visits in the cited NVUM round; lower backpacking demand than Sierra core |
| 41 | Lassen National Forest | 40 | 4 | `[-122.3027, 39.6721, -120.5724, 40.9280]` | Lassen NF recorded about 323k national forest visits in the cited NVUM round; some use is captured by Lassen Volcanic NP priority |
| 42 | Modoc National Forest | 38 | 4 | `[-121.6854, 40.9054, -120.0935, 41.9974]` | Modoc NF recorded about 155k national forest visits in the cited NVUM round; lowest-priority California forest for hiking demand |

## National forest coverage matrix

The ranked inventory intentionally covers high-use forest **cores** before entire forests. This matrix keeps the full national-forest inventory visible so no forest is forgotten. Bounds below are full-unit PAD-US envelopes and can include out-of-state portions; they are not initial download recommendations.

| Forest/unit | Full-unit envelope `[W,S,E,N]` | Coverage path |
| --- | --- | --- |
| Angeles National Forest | `[-118.7977, 34.1396, -117.5935, 34.7527]` | Rank 6 is the full-forest candidate. Refine high-use subareas first if size requires it. |
| Cleveland National Forest | `[-117.6734, 32.6537, -116.3772, 33.8601]` | Rank 28 covers Cuyamaca/Pine Creek/Hauser. Backfill San Mateo Canyon, Agua Tibia, northern Cleveland and the remaining southern districts later. |
| Eldorado National Forest | `[-120.8769, 38.4457, -119.8403, 39.1001]` | Rank 4 covers the Tahoe/Desolation high-use edge and rank 25 touches the Mokelumne edge. Backfill Crystal Basin, Highway 50 and remaining forest lands after those. |
| Humboldt-Toiyabe National Forest (CA portion) | `[-120.1479, 35.9111, -115.4313, 39.7364]` | Rank 26 covers Hoover and rank 25 covers shared central Sierra edges. Treat the rest as low-priority backfill because most of the forest is outside California. |
| Inyo National Forest | `[-119.3236, 36.0389, -117.9650, 38.1445]` | Ranks 3, 8 and 15 cover the highest-use Sierra wilderness cores. Backfill the White/Inyo Mountains, front-country corridors and remaining forest later. |
| Klamath National Forest | `[-123.7193, 40.9922, -121.6046, 42.0864]` | Rank 32 covers the Marble/Russian edge. Treat remaining Klamath coverage as northern-backfill work after Trinity Alps and Shasta. |
| Lake Tahoe Basin Management Unit | `custom polygon required` | Rank 4 is the priority coverage path. PAD-US did not expose this as a distinct unit in the service used here, so materialize the basin polygon from USFS/official ownership data. |
| Lassen National Forest | `[-122.3027, 39.6721, -120.5724, 40.9280]` | Rank 41 is the full-forest completeness candidate; rank 13 covers the adjacent national park core first. |
| Los Padres National Forest | `[-121.9074, 34.3917, -118.7427, 36.4041]` | Ranks 11, 30 and 31 cover Big Sur/Ventana, Sespe and San Rafael/Dick Smith. Backfill the remaining northern and southern forest in corridor-sized pieces. |
| Mendocino National Forest | `[-123.1882, 39.0706, -122.1897, 40.1823]` | Rank 39 is the full-forest completeness candidate. No wave-1/2 high-use core is currently identified. |
| Modoc National Forest | `[-121.6854, 40.9054, -120.0935, 41.9974]` | Rank 42 is the full-forest completeness candidate; low hiking demand relative to other California units. |
| Plumas National Forest | `[-121.4726, 39.3681, -120.0431, 40.3198]` | Rank 40 is the full-forest completeness candidate. Bucks Lake and Lakes Basin can be promoted earlier if user demand shows it. |
| Rogue River-Siskiyou National Forest (CA portions) | `[-124.4238, 41.8806, -122.1662, 43.1332]` | Not a standalone ranked candidate. Cover California portions as part of Smith River/Siskiyou backfill rather than the full Oregon-centered unit. |
| San Bernardino National Forest | `[-117.6566, 33.4994, -116.3189, 34.3835]` | Rank 7 is the full-forest candidate. Resolve overlap with rank 17 by assigning San Jacinto/Santa Rosa coverage to the more specific pack. |
| Sequoia National Forest | `[-119.3135, 35.3756, -118.0098, 36.8980]` | Ranks 15 and 37 cover Golden Trout and Domeland/Kiavah. Add Giant Sequoia National Monument/front-country corridors before a full-forest backfill. |
| Shasta-Trinity National Forest | `[-123.5857, 40.0753, -121.3317, 41.5832]` | Ranks 16 and 24 cover the highest-use Shasta/Castle Crags and Trinity Alps cores. Backfill the rest after those. |
| Sierra National Forest | `[-119.9262, 36.8345, -118.6641, 37.7296]` | Ranks 3, 8 and 35 cover John Muir/Ansel Adams edges and Kaiser/Dinkey. Backfill the remaining forest after those. |
| Six Rivers National Forest | `[-124.0956, 40.0170, -123.1265, 41.9970]` | Rank 38 covers Smith River NRA. Add Siskiyou Wilderness and remaining Six Rivers coverage later. |
| Stanislaus National Forest | `[-120.4851, 37.6424, -119.5964, 38.5820]` | Ranks 14 and 25 cover Emigrant and Carson-Iceberg/Mokelumne. Backfill the remaining forest after those. |
| Tahoe National Forest | `[-121.1667, 38.9962, -120.0054, 39.7958]` | Rank 4 covers the basin-edge high-use portion only. Backfill the broader Tahoe National Forest after Granite Chief/Auburn-area demand is reviewed. |

## National-park and federal-parkland coverage view

All nine California national parks are represented in the ranked inventory: Yosemite, Sequoia, Kings Canyon, Joshua Tree, Death Valley, Lassen Volcanic, Redwood, Pinnacles, and Channel Islands. Sequoia and Kings Canyon are combined because they are contiguous, jointly administered, and tied together by High Sierra/JMT use.

Other high-value federal parklands in the inventory include Point Reyes National Seashore, Golden Gate National Recreation Area, Santa Monica Mountains National Recreation Area, Mojave National Preserve, Muir Woods National Monument, Devils Postpile National Monument, San Gabriel Mountains National Monument, Santa Rosa/San Jacinto Mountains National Monuments, and King Range National Conservation Area. Lower hiking-priority federal units such as Cabrillo, Lava Beds, Castle Mountains, César E. Chávez, Carrizo Plain, Berryessa Snow Mountain, and small historic/commemorative units remain unranked backlog rather than wave-1 offline hiking regions.

## State-park coverage view

State parks already represented in ranked candidates include:

- **High/backbone demand:** Mount San Jacinto, Mount Diablo, Anza-Borrego, Cuyamaca Rancho, Humboldt Redwoods, Calaveras Big Trees, Castle Crags.
- **Coastal/redwood hiking clusters:** Big Basin, Castle Rock, Henry Cowell, Portola, Butano, Pfeiffer Big Sur, Julia Pfeiffer Burns, Andrew Molera, Limekiln, Point Mugu, Malibu Creek, Leo Carrillo, Del Norte Coast Redwoods, Jedediah Smith Redwoods, Prairie Creek Redwoods.
- **Regionally important connectors:** Mount Tamalpais, Samuel P. Taylor, Sinkyone Wilderness.

Notable hiking-heavy state units **not yet in the top 42** that should be reviewed before locking wave 3/4:

- Torrey Pines State Natural Reserve / State Beach — very high day-hiking demand, but small and well-connected.
- Crystal Cove State Park — significant Orange County hiking and backcountry camps.
- Chino Hills State Park — high regional day use.
- Sonoma Coast, Salt Point, Armstrong Redwoods/Austin Creek — high recreation use, lower backpacking priority.
- McArthur-Burney Falls Memorial, Palomar Mountain, Grover Hot Springs, Emerald Bay, D. L. Bliss and Donner Memorial — useful additions, with the Tahoe units partly covered by the Lake Tahoe footprint decision.
- Auburn State Recreation Area — very important day-use trail network, but outside the initial wilderness-first emphasis.

California has roughly 280 state-park units. This plan deliberately excludes most beach, historic, OHV, and small urban units from the first offline-database priority list. They can be cheap additions later because the same state archive can be sliced quickly once the scaling pipeline exists.

## Other popular regions and corridor products

Several important hiking products are **corridors**, not administrative polygons. Do not force them into standalone rectangular parks:

- **John Muir Trail:** primarily served by Yosemite, Ansel Adams, John Muir, and Sequoia–Kings coverage. After those land, package a corridor manifest that depends on overlapping regions or grid cells.
- **Pacific Crest Trail:** cross-cuts nearly every region. Use grid-sharded routing/vector coverage rather than duplicating PCT data in each park pack.
- **Tahoe Rim Trail:** primarily Lake Tahoe/Desolation plus broader Tahoe/Toiyabe/Eldorado backfill.
- **Lost Coast Trail:** covered by King Range/Sinkyone.
- **Backbone Trail:** covered by Santa Monica Mountains.
- **Skyline-to-the-Sea:** covered by Santa Cruz Mountains, but validate current post-fire routing/access.
- **Trans-Catalina Trail:** a future custom island/corridor candidate not currently represented in PAD-US priority candidates.
- **Bay Area Ridge Trail and East Bay regional connectors:** important regional networks; rank 20 currently defines only the Mount Diablo authoritative core and requires a connector inventory before implementation.

## Interpretation and overlap warnings

- **San Bernardino vs. San Jacinto:** San Bernardino National Forest geographically includes land overlapping or adjacent to the San Jacinto/Santa Rosa complex. Build the more specific San Jacinto pack first or subtract it from the broad forest footprint before advertising both.
- **Yosemite/John Muir/Ansel Adams/SEKI:** these are adjacent and sometimes boundary-touching pieces of one High Sierra system. Keep exact polygons non-overlapping where possible, but do not omit gateway corridors simply because they fall outside a wilderness boundary.
- **Redwood:** use the co-managed national/state complex as one product even though the legal units differ.
- **Marin:** the full Golden Gate NRA selector includes urban San Francisco and other non-core lands. Decide whether the hiking product should use the full NRA boundary or a Marin-focused subset.
- **Santa Monica:** verify whether the NRA geometry includes marine/non-trail portions before using it as an exact footprint.
- **Mount Diablo/East Bay:** the PAD-US state-park polygon is only the core. The popular network depends on adjacent East Bay regional lands; rank 20 is incomplete until those connectors are inventoried.
- **San Diego mountains:** the planning envelope includes Mount Laguna connectors not represented by the three PAD-US component selectors. It must be replaced by a curated polygon before build.
- **Lake Tahoe:** the rank-4 envelope is a manual planning rectangle. Replace it with a California-side basin polygon clipped at the state line, then decide whether to include Nevada-side continuous trail context.

## Recommended implementation sequence

For each candidate, regardless of wave:

1. **Approve or adjust the boundary.** Fetch/materialize `data-pipeline/boundary-sources/<region-id>-padus.geojson` from the inventory selectors or document the custom authoritative source. Generate `data-pipeline/footprints/<region-id>-plan.json` with `plan_pack_footprint.py`; include gateway corridors and record exclusions.
2. **Freeze fixtures.** Convert the starter fixture names in the JSON into coordinates for gateway, interior, edge, and outside-negative tests.
3. **Estimate before building.** Use the state-archive slicing architecture to estimate base/terrain/contour bytes and build time. Split very large units if the offline download would be unreasonable.
4. **Check overlap.** Compare against already-shipped regions and assign or subtract overlapping coverage deliberately.
5. **Build through config only.** No new region-specific renderer branches in iOS or web.
6. **Run the normal release gate.** Archive parity, edge transects, terrain mask/hillshade behavior, Unicode labels, routing connectivity, offline search, and physical-device evidence.
7. **Record a release report.** Include exact source snapshots, PAD-US retrieval date, fixture results, component sizes, known gaps, and overlap decisions.

## Immediate next decisions

1. **Product ranking review:** confirm whether overnight/backpacking demand should outweigh very high urban day-hiking demand. If not, promote Torrey Pines, Crystal Cove, Chino Hills, Auburn SRA, Mission Trails, Griffith Park, and similar small high-use networks into the candidate list.
2. **Current five-pack build batch:** the active batch is Sequoia–Kings Canyon, John Muir Wilderness, Joshua Tree, Angeles/San Gabriel Mountains, and Santa Cruz Mountains Redwoods. Measure actual component sizes and validate gateway/connectors before publishing; Santa Cruz is included by explicit product request even though it is rank 21. Every production pack in this batch must satisfy the 50-popular-hike included-route requirement. Because the first Santa Cruz pack briefly shipped as `santa-cruz-mountains-v1-github1`, the corrected Santa Cruz production revision must declare that revision in `replaces` so installed clients retire the withdrawn footprint.
3. **Gateway inventory:** for John Muir, Ansel Adams, Emigrant, Golden Trout, Hoover, and wilderness-heavy regions, list trailheads/roads that must be inside coverage even though they lie outside the legal wilderness polygon.
4. **Regional connector inventory:** define the East Bay, Marin, Santa Monica, Santa Cruz, and San Diego connector networks using local agency open-space data rather than relying only on PAD-US state/federal units.
5. **Current-source refresh:** update NPS/state/USFS popularity inputs before final build ordering; this v0 uses the most readily auditable consolidated sources rather than a live scrape.
