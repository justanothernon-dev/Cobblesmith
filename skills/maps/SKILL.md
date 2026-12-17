---
name: maps
description: Find places, routes, live transit departures, and Look Around views via Apple Maps (cobble maps).
---

# Maps

No API key or macOS privacy permission required. Pass `--help` to any subcommand for all flags.

## Directions, places, departures, & Look Around

```sh
cobble maps directions --origin "350 5th Ave, New York, NY 10118" --destination "Prospect Park, Brooklyn"                                     # transit default; Up to 3 routes (mapsUrl, legs, fareText)
cobble maps directions --origin "350 5th Ave, New York, NY 10118" --destination "Bryant Park, Manhattan" --mode walk                          # walk|drive|cycle|transit
cobble maps directions --origin "350 5th Ave, New York, NY 10118" --destination "Prospect Park, Brooklyn" --arrive-by 2030-05-05T09:00:00-05:00  # or --depart-at
cobble maps search "coffee" --near "Bryant Park, Manhattan" --radius 0.5                                                                      # --radius in miles (default 3)
cobble maps get place:I1234567890ABCDEF                                                                                                       # full place details from a place:<id>
cobble maps departures --station "Times Sq-42 St" --near "Bryant Park, Manhattan" --line 7                                                    # check station/otherStations and active incidents
cobble maps look-around --at "350 5th Ave, New York, NY 10118"                                                                                # saves JPEG (--out, --overwrite)
```

## Notes

- **Explicit locations:** `cobble maps` never reads the device's current location — ask where the user is when needed, include borough/postal code (so `<name>, New York` resolves accurately), and verify echoed `origin`/`destination`.
- **Transit availability:** if transit returns `capability_unavailable`, check `maps.transitBridge` via `cobble doctor`; `walk`, `drive`, and `cycle` still work.
