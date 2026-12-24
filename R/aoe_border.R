#' Classify Points by Distance from a Border
#'
#' Given a set of points and a border (line), `aoe_border()` classifies
#' points by their side relative to the border and their distance from it.
#' Creates equal-area buffer zones on both sides of the border.
#'
#' @param points An `sf` object with POINT geometries, or a data.frame with
#'   coordinate columns. `sf` points in another CRS are transformed to the CRS
#'   of `border`; data.frame coordinates are read as being in the CRS of
#'   `border`.
#' @param border An `sf` object with LINESTRING or MULTILINESTRING geometry
#'   representing the border.
#' @param width Buffer width in meters (for projected CRS) or degrees (for
#'   geographic CRS). Creates core zone within this distance of the border.
#'   A single positive number. Cannot be used together with `area`.
#' @param area Target area for each side's core zone. The function finds the
#'   buffer width that produces this area per side. If `mask` is provided,
#'   the width is adjusted to achieve the target area *after* masking.
#'   Cannot be used together with `width`.
#' @param halo_width Width of the halo zone beyond the core, a single
#'   non-negative number (`0` gives core zones only). If `NULL` (default),
#'   equals the core width for symmetric zones.
#' @param halo_area Target area for each side's halo zone. Alternative to
#'   `halo_width`. If `NULL` and `halo_width` is `NULL`, defaults to equal
#'   area as core.
#' @param mask Optional mask for clipping the buffer zones. Can be:
#'   - `sf` object with POLYGON or MULTIPOLYGON geometry
#'   - `"land"`: use the bundled global land mask to exclude sea areas
#' @param bbox Optional bounding box to limit the study area. Can be:
#'   - `sf` or `sfc` object (uses its bounding box)
#'   - Named vector: `c(xmin = ..., ymin = ..., xmax = ..., ymax = ...)`
#'   - `NULL`: no bbox restriction (uses buffer extent)
#' @param side_names Character vector of length 2 naming the sides.
#'   Default is `c("side_1", "side_2")`. The first name is assigned to
#'   the left side of the border (when traversing from start to end).
#' @param coords Column names for coordinates when `points` is a data.frame.
#'
#' @return An `aoe_border_result` object (extends `sf`) containing classified
#'   points with columns:
#'   \describe{
#'     \item{point_id}{Original point identifier}
#'     \item{side}{Which side of the border: value from `side_names`}
#'     \item{aoe_class}{Distance class: `"core"` or `"halo"`}
#'   }
#'   Points outside the study area are pruned (not returned).
#'
#' @details
#' The function creates symmetric buffer zones around a border line:
#'
#' 1. **Core zone**: Points within `width` (or `area`) distance of the border
#' 2. **Halo zone**: Points beyond core but within `width + halo_width`
#' 3. **Pruned**: Points outside the halo zone (not returned)
#'
#' Each zone is split along the border line to determine which side the point
#' falls on. A location lies on the left or the right of the border according
#' to the border segment nearest to it, so the two sides follow a curved border
#' along its whole length. Beyond the two ends of the border, the sides are
#' separated by the straight continuation of its first and last segment.
#'
#' ## Equal area across sides
#' When using the `area` parameter, the buffer width is calculated to produce
#' equal area on both sides of the border. With masking, the width is adjusted
#' so that the *masked* area on each side equals the target.
#'
#' @examples
#' library(sf)
#'
#' # Create a border line
#' border <- st_as_sf(
#'   data.frame(id = 1),
#'   geometry = st_sfc(st_linestring(matrix(
#'     c(0, 0, 100, 100), ncol = 2, byrow = TRUE
#'   ))),
#'   crs = 32631
#' )
#'
#' # Create points
#' pts <- st_as_sf(
#'   data.frame(id = 1:6),
#'   geometry = st_sfc(
#'     st_point(c(10, 20)),   # near border, side 1
#'     st_point(c(30, 10)),   # near border, side 2
#'     st_point(c(50, 80)),   # far from border, side 1
#'     st_point(c(80, 40)),   # far from border, side 2
#'     st_point(c(5, 5)),     # very close to border
#'     st_point(c(200, 200))  # outside study area
#'   ),
#'   crs = 32631
#' )
#'
#' # Classify by distance from border
#' result <- aoe_border(pts, border, width = 20)
#'
#' @importFrom grDevices rgb
#' @importFrom graphics legend
#' @export
aoe_border <- function(points, border, width = NULL, area = NULL,
                       halo_width = NULL, halo_area = NULL,
                       mask = NULL, bbox = NULL,
                       side_names = c("side_1", "side_2"),
                       coords = NULL) {

  # Input validation
  if (!inherits(border, "sf") && !inherits(border, "sfc")) {
    stop("`border` must be an sf or sfc object with LINESTRING geometry", call. = FALSE)
  }

  # Handle mask: "land" = use global land mask
  if (is.character(mask) && length(mask) == 1 && tolower(mask) == "land") {
    mask <- getExportedValue("areaOfEffect", "land")
  }

  # Convert inputs to sf
  border <- to_sf(border)
  crs <- sf::st_crs(border)
  points <- to_sf(points, crs, coords)
  mask <- to_sf(mask, crs)

  if (!inherits(points, "sf")) {
    stop("`points` must be an sf object or a data.frame with coordinate columns",
         call. = FALSE)
  }

  # Validate geometry types
  border_type <- unique(sf::st_geometry_type(border))
  if (!all(border_type %in% c("LINESTRING", "MULTILINESTRING"))) {
    stop("`border` must have LINESTRING or MULTILINESTRING geometry", call. = FALSE)
  }

  if (!all(sf::st_geometry_type(points) == "POINT")) {
    stop("`points` must have POINT geometry", call. = FALSE)
  }

  points_crs <- sf::st_crs(points)
  if (is.na(points_crs) != is.na(crs)) {
    stop("`points` and `border` must both have a CRS, or both have none",
         call. = FALSE)
  }
  if (!is.na(crs) && points_crs != crs) {
    points <- sf::st_transform(points, crs)
  }

  # Validate width/area parameters
  if (!is.null(width) && !is.null(area)) {
    stop("Cannot specify both `width` and `area`. Use one or the other.", call. = FALSE)
  }

  if (is.null(width) && is.null(area)) {
    stop("Must specify either `width` or `area`", call. = FALSE)
  }

  if (!is.null(halo_width) && !is.null(halo_area)) {
    stop("Cannot specify both `halo_width` and `halo_area`.", call. = FALSE)
  }

  check_single_number(width, "width")
  check_single_number(area, "area")
  check_single_number(halo_width, "halo_width", allow_zero = TRUE)
  check_single_number(halo_area, "halo_area")

  # Validate side_names
  if (!is.character(side_names) || length(side_names) != 2 ||
      anyNA(side_names) || side_names[1] == side_names[2]) {
    stop("`side_names` must be two different character strings", call. = FALSE)
  }

  # Create point IDs
  point_ids <- if (!is.null(row.names(points))) {
    row.names(points)
  } else {
    as.character(seq_len(nrow(points)))
  }
  points$.point_id_internal <- point_ids

  # Prepare mask
  mask_geom <- NULL
  if (!is.null(mask)) {
    mask <- sf::st_transform(mask, crs)
    mask_geom <- sf::st_union(sf::st_geometry(mask))
    mask_geom <- sf::st_make_valid(mask_geom)
    sf::st_crs(mask_geom) <- crs
  }

  # Union border geometry
  border_geom <- sf::st_union(sf::st_geometry(border))
  border_geom <- sf::st_make_valid(border_geom)

  # Calculate core width
  if (!is.null(width)) {
    core_width <- width
  } else {
    # Find width that gives target area per side
    core_width <- find_border_width(border_geom, area, mask_geom, crs)
  }

  # Calculate halo width
  if (!is.null(halo_width)) {
    halo_w <- halo_width
  } else if (!is.null(halo_area)) {
    # Find additional width for halo
    halo_w <- find_halo_width(border_geom, core_width, halo_area, mask_geom, crs)
  } else {
    # Default: halo width equals core width (equal areas without masking)
    halo_w <- core_width
  }

  total_width <- core_width + halo_w

  # Create buffer zones
  core_buffer <- sf::st_buffer(border_geom, core_width)
  total_buffer <- sf::st_buffer(border_geom, total_width)

  # Apply bbox if provided
  if (!is.null(bbox)) {
    bbox_poly <- bbox_to_polygon(bbox, crs)
    core_buffer <- sf::st_intersection(core_buffer, bbox_poly)
    total_buffer <- sf::st_intersection(total_buffer, bbox_poly)
  }

  # Apply mask if provided
  if (!is.null(mask_geom)) {
    core_buffer <- sf::st_intersection(core_buffer, mask_geom)
    total_buffer <- sf::st_intersection(total_buffer, mask_geom)
  }

  core_buffer <- sf::st_make_valid(core_buffer)
  total_buffer <- sf::st_make_valid(total_buffer)

  # Split buffers along the border line to get two sides
  split_result_core <- split_by_line(core_buffer, border_geom, crs)
  split_result_total <- split_by_line(total_buffer, border_geom, crs)

  side1_core <- split_result_core$side1
  side2_core <- split_result_core$side2
  side1_total <- split_result_total$side1
  side2_total <- split_result_total$side2

  # Halo = total minus core
  side1_halo <- zone_difference(side1_total, side1_core)
  side2_halo <- zone_difference(side2_total, side2_core)

  # Classify points; the first matching zone wins for points on a shared edge
  zones <- list(side1_core, side2_core, side1_halo, side2_halo)
  zone_side <- side_names[c(1, 2, 1, 2)]
  zone_class <- c("core", "core", "halo", "halo")
  in_zone <- vapply(zones, function(zone) {
    lengths(sf::st_intersects(points, zone)) > 0
  }, logical(nrow(points)))
  in_zone <- matrix(in_zone, nrow = nrow(points))
  zone_idx <- apply(in_zone, 1, function(hit) if (any(hit)) which(hit)[1] else NA_integer_)
  zone_idx <- as.integer(zone_idx)
  keep <- !is.na(zone_idx)

  result <- points[keep, ]
  result$point_id <- result$.point_id_internal
  result$side <- zone_side[zone_idx[keep]]
  result$aoe_class <- zone_class[zone_idx[keep]]
  result$.point_id_internal <- NULL

  geom_col <- attr(result, "sf_column")
  other_cols <- setdiff(names(result), c("point_id", "side", "aoe_class", geom_col))
  result <- result[, c("point_id", "side", "aoe_class", other_cols, geom_col)]

  row.names(result) <- NULL

  # Store geometries for plotting/analysis
  geometries <- list(
    border = border_geom,
    side1_core = side1_core,
    side2_core = side2_core,
    side1_halo = side1_halo,
    side2_halo = side2_halo,
    side_names = side_names
  )

  # Create result object
  class(result) <- c("aoe_border_result", class(result))
  attr(result, "border_geometries") <- geometries
  attr(result, "core_width") <- core_width
  attr(result, "halo_width") <- halo_w
  attr(result, "area") <- area
  attr(result, "halo_area") <- halo_area

  result
}


#' Check that an optional argument is a single finite number
#'
#' @param x Value to check; `NULL` is accepted.
#' @param name Argument name used in the error message.
#' @param allow_zero If `TRUE`, zero is accepted.
#'
#' @return `x`, invisibly.
#' @noRd
check_single_number <- function(x, name, allow_zero = FALSE) {
  if (is.null(x)) {
    return(invisible(x))
  }
  ok <- is.numeric(x) && length(x) == 1 && is.finite(x) &&
    (x > 0 || (allow_zero && x == 0))
  if (!ok) {
    stop(sprintf("`%s` must be a single %s number", name,
                 if (allow_zero) "non-negative" else "positive"),
         call. = FALSE)
  }
  invisible(x)
}


#' Find buffer width that produces target area per side
#'
#' @param border_geom Border line geometry (sfc)
#' @param target_area Target area for each side
#' @param mask_geom Optional mask geometry
#' @param crs CRS of the geometries
#'
#' @return Buffer width
#' @keywords internal
find_border_width <- function(border_geom, target_area, mask_geom, crs) {
  area_at <- function(w) {
    buffer <- border_buffer(border_geom, w, mask_geom)
    as.numeric(sf::st_area(split_by_line(buffer, border_geom, crs)$side1))
  }

  search_width(area_at, target_area, border_geom,
               "Width search did not fully converge")
}


#' Find additional halo width for target halo area
#'
#' @param border_geom Border line geometry
#' @param core_width Width of core zone
#' @param target_halo_area Target area for halo per side
#' @param mask_geom Optional mask geometry
#' @param crs CRS
#'
#' @return Additional width for halo
#' @keywords internal
find_halo_width <- function(border_geom, core_width, target_halo_area, mask_geom, crs) {
  core_buffer <- border_buffer(border_geom, core_width, mask_geom)
  core_side1 <- split_by_line(core_buffer, border_geom, crs)$side1

  area_at <- function(w) {
    total_buffer <- border_buffer(border_geom, core_width + w, mask_geom)
    total_side1 <- split_by_line(total_buffer, border_geom, crs)$side1
    as.numeric(sf::st_area(zone_difference(total_side1, core_side1)))
  }

  search_width(area_at, target_halo_area, border_geom,
               "Halo width search did not fully converge")
}


#' Buffer a border line and clip the buffer to a mask
#'
#' @param border_geom Border line geometry (sfc)
#' @param width Buffer width
#' @param mask_geom Optional mask geometry
#'
#' @return Buffer polygon (sfc)
#' @noRd
border_buffer <- function(border_geom, width, mask_geom) {
  buffer <- sf::st_buffer(border_geom, width)
  if (!is.null(mask_geom)) {
    buffer <- sf::st_intersection(buffer, mask_geom)
  }
  sf::st_make_valid(buffer)
}


#' Bisect for the width at which a one-sided area reaches a target
#'
#' A strip of width `w` along a line of length `L` covers about `L * w` on
#' each side of the line, so `target_area / L` is the unmasked estimate. The
#' search bracket runs from a twentieth of that estimate to five times it,
#' which leaves room for a mask that removes part of the strip.
#'
#' @param area_at Function returning the one-sided area for a given width.
#' @param target_area Target one-sided area.
#' @param border_geom Border line geometry (sfc).
#' @param not_converged Warning text used when the tolerance is not reached.
#'
#' @return Width at which `area_at()` is within 1% of `target_area`.
#' @noRd
search_width <- function(area_at, target_area, border_geom, not_converged) {
  w_estimate <- target_area / as.numeric(sf::st_length(border_geom))
  w_low <- w_estimate / 20
  w_high <- w_estimate * 5

  for (iter in 1:50) {
    w_mid <- (w_low + w_high) / 2
    area_mid <- area_at(w_mid)

    if (abs(area_mid - target_area) / target_area < 0.01) {
      return(w_mid)
    }

    if (area_mid < target_area) {
      w_low <- w_mid
    } else {
      w_high <- w_mid
    }
  }

  warning(not_converged, call. = FALSE)
  w_mid
}


#' Subtract an inner zone from an outer zone
#'
#' @param outer,inner Polygon geometries (sfc); either may be empty.
#'
#' @return Valid geometry of `outer` minus `inner`.
#' @noRd
zone_difference <- function(outer, inner) {
  if (all(sf::st_is_empty(outer)) || all(sf::st_is_empty(inner))) {
    return(outer)
  }
  sf::st_make_valid(sf::st_difference(outer, inner))
}


#' Split a polygon along a border line into its two sides
#'
#' The polygon is cut along the border and along the straight continuation of
#' each open border end, and every resulting piece is assigned to the left
#' (side 1) or right (side 2) of the border by the border segment nearest to
#' it. The cut is made on the coordinates as planar values.
#'
#' @param polygon Polygon geometry to split
#' @param line Line geometry to split by
#' @param crs CRS
#'
#' @return List with side1 and side2 geometries
#' @keywords internal
split_by_line <- function(polygon, line, crs) {
  empty <- sf::st_sfc(sf::st_polygon(), crs = crs)

  poly <- sf::st_set_crs(sf::st_zm(sf::st_geometry(polygon)), NA)
  poly <- poly[!sf::st_is_empty(poly)]
  poly <- poly[sf::st_dimension(poly) == 2]
  if (length(poly) == 0) {
    return(list(side1 = empty, side2 = empty))
  }
  if (any(sf::st_geometry_type(poly) == "GEOMETRYCOLLECTION")) {
    poly <- sf::st_collection_extract(poly, "POLYGON")
  }
  poly <- sf::st_union(poly)

  border <- sf::st_set_crs(sf::st_zm(sf::st_geometry(line)), NA)
  bbox <- sf::st_bbox(c(sf::st_as_sfc(sf::st_bbox(poly)),
                        sf::st_as_sfc(sf::st_bbox(border))))
  reach <- 2 * sqrt((bbox[["xmax"]] - bbox[["xmin"]])^2 +
                      (bbox[["ymax"]] - bbox[["ymin"]])^2)
  blades <- border_blades(border, reach)

  blade_lines <- sf::st_sfc(lapply(blades, function(blade) sf::st_linestring(blade$xy)))
  boundary <- sf::st_cast(sf::st_boundary(poly), "MULTILINESTRING")
  network <- sf::st_union(c(boundary, sf::st_cast(blade_lines, "MULTILINESTRING")))
  faces <- sf::st_collection_extract(sf::st_polygonize(network), "POLYGON")
  inside <- lengths(sf::st_intersects(sf::st_point_on_surface(faces), poly)) > 0
  faces <- faces[inside]

  face_side <- side_of_border(sf::st_coordinates(sf::st_point_on_surface(faces)), blades)

  collect <- function(side) {
    if (!any(face_side == side)) {
      return(empty)
    }
    sf::st_set_crs(sf::st_union(faces[face_side == side]), crs)
  }

  list(side1 = collect(1L), side2 = collect(2L))
}


#' Border parts with their open ends continued in a straight line
#'
#' Each connected part of the border becomes one blade. An open end is
#' continued along the direction of its end segment for `reach` units, or up
#' to the first place where that continuation meets the border again.
#'
#' @param border Border line geometry (sfc) without CRS.
#' @param reach Length of the continuation of an open end.
#'
#' @return List of blades, each a list with the vertex matrix `xy` and the
#'   flag `closed`.
#' @noRd
border_blades <- function(border, reach) {
  merged <- sf::st_union(border)
  if (inherits(merged[[1]], "MULTILINESTRING")) {
    merged <- sf::st_line_merge(merged)
  }
  parts <- lapply(sf::st_cast(merged, "LINESTRING"), function(part) {
    xy <- unclass(part)[, 1:2, drop = FALSE]
    repeated <- c(FALSE, rowSums(abs(diff(xy))) == 0)
    xy[!repeated, , drop = FALSE]
  })
  parts <- parts[vapply(parts, nrow, integer(1)) >= 2]

  segments <- do.call(rbind, lapply(parts, function(xy) {
    cbind(xy[-nrow(xy), , drop = FALSE], xy[-1, , drop = FALSE])
  }))

  # End of the continuation that starts at `from` and points away from `inner`
  continue_end <- function(from, inner) {
    direction <- (from - inner) / sqrt(sum((from - inner)^2))
    ex <- segments[, 3] - segments[, 1]
    ey <- segments[, 4] - segments[, 2]
    ax <- segments[, 1] - from[1]
    ay <- segments[, 2] - from[2]
    denom <- direction[1] * ey - direction[2] * ex
    along_ray <- (ax * ey - ay * ex) / denom
    along_segment <- (ax * direction[2] - ay * direction[1]) / denom
    crossing <- is.finite(along_ray) & along_ray > reach * 1e-9 &
      along_ray <= reach & along_segment >= 0 & along_segment <= 1
    from + direction * if (any(crossing)) min(along_ray[crossing]) else reach
  }

  lapply(parts, function(xy) {
    n <- nrow(xy)
    closed <- all(xy[1, ] == xy[n, ])
    if (!closed) {
      xy <- rbind(continue_end(xy[1, ], xy[2, ]), xy, continue_end(xy[n, ], xy[n - 1, ]))
    }
    list(xy = unname(xy), closed = closed)
  })
}


#' Side of the border on which each location lies
#'
#' The side is taken from the nearest border segment: left of its direction
#' of travel is side 1, right is side 2, and a location on the line itself
#' counts as side 1. Where the nearest border location is a vertex, the
#' location lies on the outside of the turn the border makes there, which is
#' the right for a left turn and the left for a right turn.
#'
#' @param xy Two-column matrix of locations.
#' @param blades Blades as returned by `border_blades()`.
#'
#' @return Integer vector of side assignments (1 or 2).
#' @noRd
side_of_border <- function(xy, blades) {
  side_of_blade <- function(p, blade) {
    n_seg <- nrow(blade$xy) - 1L
    a <- blade$xy[-(n_seg + 1L), , drop = FALSE]
    e <- blade$xy[-1, , drop = FALSE] - a
    rel_x <- p[1] - a[, 1]
    rel_y <- p[2] - a[, 2]

    along <- (rel_x * e[, 1] + rel_y * e[, 2]) / rowSums(e^2)
    clamped <- pmin(1, pmax(0, along))
    dist2 <- (rel_x - clamped * e[, 1])^2 + (rel_y - clamped * e[, 2])^2
    j <- which.min(dist2)

    side <- if (e[j, 1] * rel_y[j] - e[j, 2] * rel_x[j] >= 0) 1L else 2L

    if (along[j] < 0 || along[j] > 1) {
      before <- if (along[j] < 0) j - 1L else j
      after <- before + 1L
      if (blade$closed) {
        before <- (before - 1L) %% n_seg + 1L
        after <- (after - 1L) %% n_seg + 1L
      }
      if (before >= 1L && after <= n_seg) {
        turn <- e[before, 1] * e[after, 2] - e[before, 2] * e[after, 1]
        if (turn != 0) {
          side <- if (turn > 0) 2L else 1L
        }
      }
    }

    c(dist2[j], side)
  }

  vapply(seq_len(nrow(xy)), function(i) {
    per_blade <- vapply(blades, function(blade) side_of_blade(xy[i, 1:2], blade), numeric(2))
    as.integer(per_blade[2, which.min(per_blade[1, ])])
  }, integer(1))
}


#' Convert bbox to polygon
#'
#' @param bbox Bounding box (sf, sfc, or named vector)
#' @param crs CRS to use
#'
#' @return sfc polygon
#' @keywords internal
bbox_to_polygon <- function(bbox, crs) {
  if (!inherits(bbox, "bbox")) {
    bbox <- sf::st_bbox(bbox)
  }

  poly <- sf::st_as_sfc(bbox)
  sf::st_crs(poly) <- crs
  poly
}


#' Print method for aoe_border_result
#'
#' @param x An aoe_border_result object
#' @param ... Additional arguments (ignored)
#'
#' @return Invisibly returns x
#' @export
print.aoe_border_result <- function(x, ...) {
  geoms <- attr(x, "border_geometries")
  side_names <- geoms$side_names

  n_total <- nrow(x)
  n_side1 <- sum(x$side == side_names[1])
  n_side2 <- sum(x$side == side_names[2])
  n_core <- sum(x$aoe_class == "core")
  n_halo <- sum(x$aoe_class == "halo")

  cat("Border AoE Result\n")
  cat(strrep("\u2500", 17), "\n", sep = "")
  cat(sprintf("Points: %d (%s: %d, %s: %d)\n",
              n_total, side_names[1], n_side1, side_names[2], n_side2))
  cat(sprintf("Classification: %d core, %d halo\n", n_core, n_halo))

  core_width <- attr(x, "core_width")
  halo_width <- attr(x, "halo_width")
  cat(sprintf("Core width: %.1f, Halo width: %.1f\n", core_width, halo_width))

  cat("\n")
  NextMethod()
}


#' Plot method for aoe_border_result
#'
#' @param x An aoe_border_result object
#' @param ... Additional arguments passed to plot
#'
#' @return NULL (called for side effect)
#' @export
plot.aoe_border_result <- function(x, ...) {
  geoms <- attr(x, "border_geometries")
  side_names <- geoms$side_names

  # Set up colors
  col_side1_core <- rgb(0.2, 0.4, 0.8, 0.3)
  col_side2_core <- rgb(0.8, 0.4, 0.2, 0.3)
  col_side1_halo <- rgb(0.2, 0.4, 0.8, 0.15)
  col_side2_halo <- rgb(0.8, 0.4, 0.2, 0.15)

  # Plot halos first (background)
  plot(geoms$side1_halo, col = col_side1_halo, border = NA, ...)
  plot(geoms$side2_halo, col = col_side2_halo, border = NA, add = TRUE)

  # Plot cores
  plot(geoms$side1_core, col = col_side1_core, border = NA, add = TRUE)
  plot(geoms$side2_core, col = col_side2_core, border = NA, add = TRUE)

  # Plot border
  plot(geoms$border, col = "black", lwd = 2, add = TRUE)

  # Plot points
  if (nrow(x) > 0) {
    pt_cols <- ifelse(x$side == side_names[1], "steelblue", "darkorange")
    pt_pch <- ifelse(x$aoe_class == "core", 16, 1)
    plot(sf::st_geometry(x), col = pt_cols, pch = pt_pch, cex = 1.2, add = TRUE)
  }

  # Legend
  legend("topright",
         legend = c(
           paste(side_names[1], "(core)"),
           paste(side_names[1], "(halo)"),
           paste(side_names[2], "(core)"),
           paste(side_names[2], "(halo)"),
           "Border"
         ),
         fill = c(col_side1_core, col_side1_halo, col_side2_core, col_side2_halo, NA),
         border = c(NA, NA, NA, NA, NA),
         col = c(NA, NA, NA, NA, "black"),
         lwd = c(NA, NA, NA, NA, 2),
         bty = "n")

  invisible(NULL)
}


#' Stratified Sampling from Border AoE Results
#'
#' Sample points from an `aoe_border_result` with control over side and/or
#' core/halo balance.
#'
#' @param x An `aoe_border_result` object returned by [aoe_border()].
#' @param n Total number of points to sample. If `NULL`, uses all available
#'   points subject to the ratio constraint.
#' @param ratio Named numeric vector specifying target proportions. Names
#'   should match the side names used in `aoe_border()` (e.g.,
#'   `c(side_1 = 0.5, side_2 = 0.5)`) or use `c(core = 0.5, halo = 0.5)`
#'   for distance-based sampling. Must sum to 1.
#' @param by Character. What to stratify by:
#'   - `"side"` (default): sample by side of the border
#'   - `"class"`: sample by core/halo classification
#' @param replace Logical. Sample with replacement? Default is `FALSE`.
#' @param ... Additional arguments (ignored).
#'
#' @return An `aoe_border_result` object containing the sampled points.
#'
#' @examples
#' library(sf)
#'
#' border <- st_as_sf(
#'   data.frame(id = 1),
#'   geometry = st_sfc(st_linestring(matrix(
#'     c(0, 0, 100, 100), ncol = 2, byrow = TRUE
#'   ))),
#'   crs = 32631
#' )
#'
#' pts <- st_as_sf(
#'   data.frame(id = 1:6),
#'   geometry = st_sfc(
#'     st_point(c(10, 20)), st_point(c(30, 10)),
#'     st_point(c(50, 80)), st_point(c(80, 40)),
#'     st_point(c(5, 5)),   st_point(c(40, 60))
#'   ),
#'   crs = 32631
#' )
#'
#' result <- aoe_border(pts, border, width = 20,
#'                      side_names = c("west", "east"))
#'
#' # Equal sampling from each side
#' balanced <- aoe_sample(result, ratio = c(west = 0.5, east = 0.5))
#'
#' # Sample by core/halo instead
#' by_class <- aoe_sample(result, ratio = c(core = 0.5, halo = 0.5),
#'                        by = "class")
#'
#' @importFrom stats setNames
#' @export
aoe_sample.aoe_border_result <- function(x, n = NULL,
                                          ratio = NULL,
                                          by = c("side", "class"),
                                          replace = FALSE,
                                          ...) {
  by <- match.arg(by)
  geoms <- attr(x, "border_geometries")
  side_names <- geoms$side_names

 # Set default ratio based on 'by'
  if (is.null(ratio)) {
    if (by == "side") {
      ratio <- setNames(c(0.5, 0.5), side_names)
    } else {
      ratio <- c(core = 0.5, halo = 0.5)
    }
  }

  # Validate ratio
  if (!is.numeric(ratio) || length(ratio) != 2) {
    stop("`ratio` must be a numeric vector of length 2", call. = FALSE)
  }
  if (abs(sum(ratio) - 1) > 1e-10) {
    stop("`ratio` must sum to 1", call. = FALSE)
  }
  if (any(ratio < 0)) {
    stop("`ratio` values must be non-negative", call. = FALSE)
  }

  # Determine stratification column and validate names
 if (by == "side") {
    strat_col <- "side"
    if (is.null(names(ratio))) {
      names(ratio) <- side_names
    }
    if (!all(names(ratio) %in% side_names)) {
      stop(sprintf("`ratio` names must match side names: '%s' and '%s'",
                   side_names[1], side_names[2]), call. = FALSE)
    }
    ratio <- ratio[side_names]  # ensure order
  } else {
    strat_col <- "aoe_class"
    if (is.null(names(ratio))) {
      names(ratio) <- c("core", "halo")
    }
    if (!all(c("core", "halo") %in% names(ratio))) {
      stop("`ratio` must have names 'core' and 'halo'", call. = FALSE)
    }
    ratio <- ratio[c("core", "halo")]
  }

  if (nrow(x) == 0) {
    return(x)
  }

  # Get indices for each stratum
  strat_values <- names(ratio)
  is_group1 <- x[[strat_col]] == strat_values[1]
  n_group1 <- sum(is_group1)
  n_group2 <- sum(!is_group1)

  group1_idx <- which(is_group1)
  group2_idx <- which(!is_group1)

  if (is.null(n)) {
    # Balanced downsampling
    if (ratio[1] > 0 && ratio[2] > 0) {
      max_n_from_g1 <- n_group1 / ratio[1]
      max_n_from_g2 <- n_group2 / ratio[2]
      n <- floor(min(max_n_from_g1, max_n_from_g2))
    } else if (ratio[1] == 0) {
      n <- n_group2
    } else {
      n <- n_group1
    }
  }

  # Calculate targets
  target_g1 <- round(n * ratio[1])
  target_g2 <- n - target_g1

  # Adjust for availability
  if (!replace) {
    actual_g1 <- min(target_g1, n_group1)
    actual_g2 <- min(target_g2, n_group2)
  } else {
    actual_g1 <- target_g1
    actual_g2 <- target_g2
  }

  # Sample
  sampled_g1 <- if (actual_g1 > 0 && length(group1_idx) > 0) {
    sample_indices(group1_idx, actual_g1, replace)
  } else {
    integer(0)
  }

  sampled_g2 <- if (actual_g2 > 0 && length(group2_idx) > 0) {
    sample_indices(group2_idx, actual_g2, replace)
  } else {
    integer(0)
  }

  sampled_idx <- c(sampled_g1, sampled_g2)

  if (length(sampled_idx) == 0) {
    result <- x[0, ]
  } else {
    result <- x[sampled_idx, ]
  }

  # Preserve class and attributes
  class(result) <- class(x)
  for (att in c("border_geometries", "core_width", "halo_width", "area", "halo_area")) {
    attr(result, att) <- attr(x, att)
  }

  # Add sample info
  info <- list()
  info[[paste0("n_", strat_values[1], "_available")]] <- n_group1
  info[[paste0("n_", strat_values[2], "_available")]] <- n_group2
  info[[paste0("n_", strat_values[1], "_sampled")]] <- length(sampled_g1)
  info[[paste0("n_", strat_values[2], "_sampled")]] <- length(sampled_g2)
  attr(result, "sample_info") <- as.data.frame(info)

  result
}
