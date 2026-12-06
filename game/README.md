# Neighborhood — open-world sandbox from OpenStreetMap

Godot 4 project that turns an OpenStreetMap extract into a drivable, walkable
3D neighbourhood: roads, extruded buildings (with collision), parks and water,
a third-person character and a car you can get in and out of.

All code here is original and MIT-compatible. No Rockstar/GTA code, no
reverse-engineered projects, no game assets. The only external input is OSM
map data (ODbL — attribution is shown in the HUD).

## Run

1. Install [Godot 4.3+](https://godotengine.org/download) (standard build, not .NET).
2. `godot --path game` — or open `game/project.godot` in the editor and press F5.

It loads, in order: `--map=<path>` on the command line
(`godot --path game -- --map=/abs/path/area.osm`), the `map_path` export on the
`Main` node, `maps/neighborhood.osm`, then the bundled synthetic
`maps/sample.osm` (a fictional 4×4-block grid).

## Your neighbourhood

**Recommended — Overture Maps + terrain** (roads, footpaths, water and land
use from OpenStreetMap; buildings merged with Microsoft/Google footprints, so
suburbs are nearly complete; plus a 4 m elevation grid):

```bash
pip install pyarrow   # the only dependency, for reading Overture's GeoParquet
python3 game/tools/fetch_overture.py --bbox SOUTH WEST NORTH EAST -o game/maps/home.osm
# e.g. Herriman, Blackridge Reservoir area:
python3 game/tools/fetch_overture.py --bbox 40.470 -112.032 40.489 -112.006 -o game/maps/herriman.osm
```

This writes `home.osm` + `home.height`; the game picks up any `.osm` in
`maps/` and its matching `.height` automatically. Takes about a minute for a
few km². Everything is clipped to the box, and the edge of the map has
invisible walls.

**Then the aerial photo** (USGS orthophoto, public domain, no key):

```bash
python3 game/tools/fetch_imagery.py game/maps/herriman.osm --pools
```

Writes `herriman.ortho.png` + `.ortho.json` at ~0.6 m/pixel; the game drapes
it over the terrain as the ground, samples each roof's real colour from it,
puts a tree on every canopy blob (sized to the blob) and sage where the
ground is dry, and places each house's garage door and driveway where the
photo shows the concrete strip in front of it. `--pools` finds backyard
pools in the photo (blue blobs away from buildings and lakes) and adds them
to the .osm as `leisure=swimming_pool`; they are carved, filled with water
and get a concrete deck. About 2 minutes for a few km².

**Downtown Salt Lake City** (600 South & Main) as a second map, about
6 km² and 2,600 buildings, reached from the pause menu's Travel buttons:

```
python3 game/tools/fetch_overture.py --bbox 40.748 -111.905 40.772 -111.878 -o game/maps/downtown.osm
```

Any other `.osm` dropped into `game/maps/` shows up there too. Downtown
brings traffic lights at every major junction (AI traffic waits on red),
one-way streets the AI respects, storefronts with awnings on commercial
buildings, plain entrances on office and apartment blocks, and the Trax
light rail: the fetcher writes the Red, Blue and Green Line tracks, the
builder lays ballast and rails, and two-car trains shuttle along each
line, pausing at stops. They are solid: do not park on the tracks.

**Then the lot lines** (Utah SGID parcels, public):

```bash
python3 game/tools/fetch_parcels.py game/maps/herriman.osm
# or, from a GeoJSON you downloaded at https://opendata.gis.utah.gov:
python3 game/tools/fetch_parcels.py game/maps/herriman.osm --geojson ~/Downloads/Parcels.geojson
```

Fences then run along real property lines (shared boundaries fenced once,
street frontage and the 9 m front setback left open) instead of a guessed
box behind each house.

**Alternative — Overpass (OSM only, flat):**

```bash
python3 game/tools/fetch_osm.py --center <lat> <lon> --radius 400
# or: --bbox SOUTH WEST NORTH EAST
```

Writes `game/maps/neighborhood.osm` (stdlib only; Overpass API; refuses areas
over 6 km² unless `--force`). You can also use **Export** on openstreetmap.org
and drop the `.osm` file into `game/maps/`.

`maps/*.osm` other than the sample is git-ignored so your home area isn't
committed by accident — remove that line from `game/.gitignore` if you want it
versioned.

## What's in the world

- **Roads** with kerbs, sidewalks (from the data), yellow centre lines on
  through roads, and driveways synthesised from each house's garage to the
  street.
- **Houses** with hipped or gabled roofs, windows on every wall, a front
  door under a small porch and a garage door on the wall that faces the
  street; a third have a brick chimney.
- **Trees** in yards, parks and woods, sage scrub on the open hillside,
  street lights, and parked cars (sedans, SUVs, pickups in nine colours)
  in driveways and along kerbs. All placed on a 1 m occupancy grid so
  nothing sits on a road, in a house or in the water; all have collision.
- **Pedestrians** (40 by default, `pedestrian_count` on the Main node)
  walking the footpath network, animating within 160 m of you. They have
  bodies: you and cars can't pass through them.
- **Traffic** (24 cars, `traffic_count`) driving the right-hand lane of the
  road network, slowing for bends and junctions, queueing behind whatever
  is ahead (including you) and pulling around parked cars.
- **Surfaces**: procedural textures with normal maps generated at startup,
  no asset files: stucco and brick walls (a quarter of houses are brick),
  shingle rows on roofs that follow each roof plane, tyre-wear lanes along
  roads, concrete paving, grainy ground.
- **Street furniture**: mailboxes at driveways, stop signs where minor roads
  meet bigger ones (and all-way at 4-way minor junctions), zebra crossings
  on every arm of a junction, front steps and a walk from each front door
  to the driveway, and vinyl backyard fences around most houses.
- **Suburb life**: trampolines in backyards, basketball hoops at the top
  of driveways, trash and recycling bins at the kerb, porch lights by
  every front door.
- **Wildlife**: mule deer grazing the open ground around the
  neighbourhood (18 by default, `deer_count`) that bolt when you come
  near, keeping off roads and out of yards, and a flock of birds overhead.
- **Pedestrians react**: a walker with a car bearing down on them stops
  and steps aside; your horn makes nearby walkers stop and look. At
  signalised crossings they wait at the kerb for the walk phase. AI cars
  stuck behind something honk.
- **Sound** with no audio files: engine note through four gears, wind with
  speed, footsteps at your pace, birds by day, crickets at night, tyre
  skid on the handbrake, your horn and the AI's.
- **Crashes have consequences**: the bodywork crumples where you hit,
  paint scuffs, damage saps the engine and smoke pours from the hood;
  at full damage the car is wrecked until R repairs it. Bins, mailboxes,
  stop signs, basketball hoops and parked cars come loose and tumble when
  you drive into them; pedestrians you hit go down and get up later.
  Trampolines bounce you when you walk onto them.
- **Police and a wanted level**: cruisers patrol (3 by default,
  `police_count`). Hitting a pedestrian or a cruiser always earns a star;
  running a red, hitting a car or shoving a parked one earns one if a
  cruiser is within 70 m. Stars (up to three) call in more cruisers,
  which chase at speed with lights and siren, ignoring signals. Stay
  110 m clear of every cruiser for 18 s and a star drops; stop next to
  one for 2.5 s and you're busted: back to the spawn, car repaired, six
  hours gone.
- **Jobs** from the pause menu: a delivery to a front door across the
  neighbourhood, a five-checkpoint race along the roads, or a taxi fare
  (stop beside the waiting passenger, they ride in the front seat, stop
  at their door and get paid by the clock), all timed,
  with GPS and glowing 3D markers; best times and counts are saved per
  map. Twenty packages are hidden around each map; walk or drive onto one
  to collect it, and the count persists.
- **Any car is yours**: E next to an AI car, a cruiser or a parked car
  takes it (its driver is gone, it leaves the traffic or the kerb). Your
  previous car stays where you left it and can be driven again; the
  oldest abandoned cars beyond six disappear once out of sight. Taking a
  car in view of a cruiser earns a star; taking a cruiser always does.
- **Weather**: clear, overcast, rain and (December to February) snow,
  changing on its own every few in-game hours or picked from the pause
  menu. Clouds dim the sun and grey the sky, rain streaks past, wets the
  roads to a shine and cuts tyre grip, thunder rolls now and then; snow
  drifts down and is slipperier still.
- **Resume**: every 20 s, on Quit and on Travel the game saves where you
  are, which car you have and its damage, the clock and the weather for
  that map, and the next launch picks up there.
- **Driving feel**: brake lights, reverse lamps, a handbrake that lets
  the rear step out, tyre smoke and skid marks left on the road.
- **A visible driver** (your character) when you're in the car.
- **Game feel**: a title card naming the place on load, a street-name
  banner when you turn onto a new street, speedometer, clock, GPS
  waypoints with a route on the minimap, a pause menu and gamepad support.
- **Day and night**: a 24-minute day (`start_hour` on Main; `[`/`]` shift it).
  Low golden sun at dawn and dusk; at night the street lamps, house windows
  and every moving car's head- and taillights come on. Real lights sit on
  the 24 lamps and the 4 cars nearest you.

Placement is seeded from the map file name, so a given map always looks the
same.

Everything is split into 128 m tiles (one mesh per category per tile, one
MultiMesh per prop kind per tile) so the renderer frustum-culls blocks you
are not looking at, and detail (trim, windows, paving, small props) stops
drawing beyond a few hundred metres. Downtown builds in about 10 s on a
laptop CPU; Herriman in about 4 s.

## Player character

By default you play a procedurally built person (articulated body, clothes,
face, randomised skin/hair/outfit via `look_seed` on the Player node) with a
procedural idle / walk / jog / sprint / jump cycle with foot planting:
stance feet are locked to the ground (two-bone leg IK, heel-to-toe roll,
pelvis drops only as far as the legs need), and when you stop or turn on the
spot the feet step back under the body. For a fully realistic,
mocap-animated person, drop a rigged `.glb` into `assets/characters/player.glb`
— see [assets/characters/README.md](assets/characters/README.md). Tested with
Mixamo exports (both cm/+Z and m/−Z conventions).

## Controls

| On foot | In car |
|---|---|
| WASD / arrows / left stick — move (camera-relative) | W / S / triggers — throttle, brake, reverse |
| Shift — sprint, Ctrl — walk, Space / A — jump | A / D / left stick — steer, Space / A — handbrake |
| Mouse / right stick — look | H / Y — horn, R — flip upright |
| E / F / X near the car — get in | E / F / X — get out (below ~20 km/h) |

M (Back on a pad) opens the full map; click sets a GPS waypoint, right
click clears it, and the route is drawn on the minimap. [ / ] shift the
time of day an hour. Esc (Start) pauses: resume, controls, draw distance
(Near / Normal / Far), shadows on or off, jump to dawn, noon, dusk or
night, travel to another map, quit. The HUD shows the street you are on when you
turn onto it, your speed while driving, the clock and the distance left
to the waypoint.

## Layout

```
project.godot, main.tscn   entry point (scene is built in code)
scripts/osm_data.gd        .osm XML parser + lat/lon -> local metres projection
scripts/map_builder.gd     roads, buildings (hip roofs), land use, water -> meshes + collision
scripts/terrain.gd         .height grid -> terrain mesh, HeightMapShape3D, edge walls
tools/fetch_overture.py    Overture Maps + AWS terrain tiles -> .osm + .height
scripts/main.gd            input map, sky/sun, spawn, enter/exit car, HUD
scripts/player.gd          CharacterBody3D on-foot controller
scripts/humanoid.gd        procedural person + walk/run animation
scripts/gltf_character.gd  drop-in rigged .glb player (auto clip matching)
scripts/car.gd             VehicleBody3D (RWD, front steer), seated driver
scripts/car_mesh.gd        low-poly sedan / SUV / pickup meshes from a side profile
scripts/occupancy.gd       1 m grid of what's where (roads, houses, water, props)
scripts/props_builder.gd   trees, scrub, parked cars, street lights (MultiMesh)
scripts/pedestrians.gd     walkers on the footpath graph
scripts/traffic.gd         AI cars on the road graph (kinematic bodies)
scripts/surfaces.gd        procedural materials: grain, brick, shingle, road wear
scripts/daylight.gd        sun/sky/fog by time of day, night lights
scripts/minimap.gd         corner minimap + full map, nearest street name, waypoints
scripts/road_graph.gd      drivable road graph + shortest route (GPS line)
scripts/hud.gd             title card, street banner, speedometer, clock, hints
scripts/pause_menu.gd      Esc menu: resume, controls, time of day, quit
scripts/audio.gd           procedural engine/wind/footsteps/birds/crickets/horn
scripts/wildlife.gd        deer that graze and flee, birds overhead
scripts/traffic_signals.gd traffic lights at major junctions
scripts/wanted.gd          stars, witnesses, chase, bust
scripts/missions.gd        delivery and race jobs, timers, best times
scripts/collectibles.gd    hidden packages
scripts/save_state.gd      per-map JSON save under user://
scripts/weather.gd         clear / overcast / rain / snow, wet roads, grip
scripts/skid_marks.gd      ring buffer of tyre marks on the road
scripts/trains.gd          light rail lines joined from rail ways, shuttling trains
scripts/ortho.gd           aerial photo: ground texture, roof colours, canopy/lawn tests
tools/fetch_imagery.py     USGS orthophoto mosaic + pool detection
tools/fetch_parcels.py     Utah SGID parcels (or a GeoJSON file) -> parcel=yes ways
scripts/camera_rig.gd      orbit camera with spring arm
tools/fetch_osm.py         Overpass downloader
tests/run_tests.gd         headless engine tests (parser, geometry, physics)
tools/test_fetch_osm.py    downloader unit tests
```

Coordinates: +X east, −Z north, origin at the centre of the map bounds.
Building height comes from `height`, else `building:levels` × 3.2 m, else a
deterministic 1–3 storeys. Road width from `width`, else `lanes` × 3.25 m,
else a per-`highway` default. Multipolygon buildings/areas use outer rings
only (courtyards are filled in).

## Tests

```bash
godot --headless --path game --script res://tests/run_tests.gd   # exits 1 on failure
cd game && python3 -m unittest discover -s tools
```

## Known limits / next steps

- Terrain comes from a ~3–10 m elevation model resampled to 4 m, so curbs,
  driveways and retaining walls aren't in it; roads are draped over it, not
  cut into it.
- Whole map is built at load time as a few merged meshes. Fine for a few km²;
  beyond that, chunk by tile and stream.
- Fences are a fixed U behind each house (no real lot lines in the data), so
  neighbours' fences sometimes run close together or stop short.
- Traffic is kinematic: it stops for you but you can't shunt it, and it
  ignores pedestrians crossing the road (they don't cross; they keep to the
  footways).
- Pedestrians don't react to you; they just can't be walked through.
