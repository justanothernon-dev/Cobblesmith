---
name: maps
description: Find places, routes, live transit departures, and Look Around views via Apple Maps (cobble maps).
---

# Maps

No API key and no macOS privacy permission required. Pass `--help` to any subcommand for all flags.

## Directions (transit default)

```sh
cobble maps directions --origin "350 5th Ave, New York, NY 10118" --destination "Prospect Park, Brooklyn"
cobble maps directions --origin "350 5th Ave, New York, NY 10118" --destination "Bryant Park, Manhattan" --mode walk
cobble maps directions --origin "350 5th Ave, New York, NY 10118" --destination "Prospect Park, Brooklyn" --arrive-by 2030-05-05T09:00:00-05:00
```

## Places, departures, & Look Around

```sh
cobble maps search "coffee" --near "Bryant Park, Manhattan" --radius 0.5
cobble maps get place:I1234567890ABCDEF
cobble maps departures --station "Times Sq-42 St" --near "Bryant Park, Manhattan" --line 7
cobble maps look-around --at "350 5th Ave, New York, NY 10118"
```

## Notes

- **Locations are always explicit:** `cobble maps` never reads the device's current location — ask where the user is when needed. Pass a street address (include borough/postal code so `<name>, New York` doesn't resolve upstate), a place name, or a `place:<id>` from an earlier result.
- **Routes:** `--mode` takes `transit`, `walk`, `drive`, or `cycle`, with at most one of `--depart-at` / `--arrive-by`. Up to 3 routes return with `durationSeconds`, `departureTime`, `arrivalTime`, `distanceMeters`, `mapsUrl`, and `legs`/`fareText` (transit) or `steps`. Pick the best fit and say why; check echoed `origin` and `destination` in case free text resolved elsewhere.
- **Search & departures:** `--radius` is in miles (default `3`, requires `--near`). On `departures`, check the resolved `station` (retry with an ID from `otherStations` if wrong) and surface any active `incidents`.
- **Look Around:** writes a JPEG and returns its `path` (`--out <path>` to choose destination, `--overwrite` to replace).
- **Transit availability:** if transit reports `capability_unavailable`, check `maps.transitBridge` via `cobble doctor`; `walk`, `drive`, and `cycle` still work.
