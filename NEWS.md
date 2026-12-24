# areaOfEffect (development version)

* `aoe_expand(method = "buffer")` treats `max_dist` as the buffer distance, as documented. Before, it was converted to a scale through the radius of a circle with the area of the support, which stopped the expansion too early for elongated supports (a 1000 x 10 strip with `max_dist = 20` was buffered by about 4).
* `aoe_border()` now assigns sides along the whole border. A location is on the left or the right of the border according to the border segment nearest to it; before, the buffer was cut along the straight line through the first and last vertex of the border, so for a curved border locations on both sides of the line could receive the same side. Results for straight borders are unchanged. The split no longer uses lwgeom, which is dropped from Suggests.
* `aoe_border()` transforms `sf` points to the CRS of `border` instead of failing with `st_crs(x) == st_crs(y) is not TRUE`.
* `aoe_border()` checks `width`, `area`, `halo_width` and `halo_area` and reports which argument is not a single positive number. `halo_width = 0` is accepted and gives core zones only.
* `aoe_border()` accepts `bbox` as a named vector, as documented.
* `aoe()`, `get_country()` and subsetting of the bundled `countries` data no longer fail with "sf_column does not point to a geometry column" when sf is not attached: the package now imports from sf, so sf's S3 methods are registered whenever areaOfEffect is loaded.

# areaOfEffect 0.2.5

* Reposition package as general spatial classification tool (not ecology-specific)
* Updated README with Statement of Need section and clearer feature descriptions
* Updated DESCRIPTION title and description to be domain-agnostic
* Added CRAN badges and installation instructions

# areaOfEffect 0.2.4

* Fixed `\dontrun{}` in `aoe_sample.aoe_border_result` example - replaced with
  complete, self-contained example that runs in < 5 seconds (CRAN policy compliance)

# areaOfEffect 0.1.0

Initial CRAN release.
## Core Functionality

* `aoe()` classifies points as "core" (inside support) or "halo" (inside scaled
  area of effect but outside original support), pruning points outside
* Default scale `sqrt(2) - 1` produces equal core and halo areas - a
  geometrically derived default requiring no parameter tuning
* Multiple supports processed independently with long format output
* Optional `mask` argument for hard boundaries (coastlines, etc.)

## S3 Class System

* `aoe_result` class extending `sf` with specialized methods
* `print()` method showing point counts, supports, and scale info
* `summary()` method returning area statistics
* `plot()` method visualizing points with support/AoE boundaries

## Helper Functions

* `aoe_summary()` for counts and proportions per support
* `aoe_geometry()` to extract original and AoE polygon geometries
* `aoe_area()` for area statistics including halo:core ratio and masking effects
