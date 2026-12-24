make_points <- function(xy, crs = 32631) {
  sf::st_as_sf(
    data.frame(id = seq_len(nrow(xy))),
    geometry = sf::st_sfc(lapply(seq_len(nrow(xy)), function(i) sf::st_point(xy[i, ])), crs = crs)
  )
}

straight_border <- function() {
  sf::st_sfc(sf::st_linestring(rbind(c(0, 0), c(100, 100))), crs = 32631)
}

# Half circle from (0, 0) over (50, 50) to (100, 0), travelled west to east
arch_border <- function() {
  theta <- seq(pi, 0, length.out = 41)
  sf::st_sfc(sf::st_linestring(cbind(50 + 50 * cos(theta), 50 * sin(theta))), crs = 32631)
}

zone_areas <- function(result) {
  geoms <- attr(result, "border_geometries")
  vapply(geoms[c("side1_core", "side2_core", "side1_halo", "side2_halo")],
         function(g) sum(as.numeric(sf::st_area(g))), numeric(1))
}

test_that("aoe_border classifies side and distance class for a straight border", {
  pts <- make_points(rbind(c(10, 20), c(30, 10), c(50, 80), c(80, 40), c(200, 200)))
  result <- aoe_border(pts, straight_border(), width = 20)

  expect_s3_class(result, "aoe_border_result")
  expect_equal(result$point_id, c("1", "2", "3", "4"))
  expect_equal(result$side, c("side_1", "side_2", "side_1", "side_2"))
  expect_equal(result$aoe_class, c("core", "core", "halo", "halo"))
})

test_that("aoe_border transforms points to the border CRS", {
  pts <- make_points(rbind(c(10, 20), c(30, 10)))
  pts_lonlat <- sf::st_transform(pts, 4326)

  result <- aoe_border(pts_lonlat, straight_border(), width = 20)

  expect_equal(sf::st_crs(result), sf::st_crs(32631))
  expect_equal(result$side, c("side_1", "side_2"))
  expect_equal(result$aoe_class, c("core", "core"))
})

test_that("aoe_border rejects points and border when only one has a CRS", {
  pts <- make_points(rbind(c(10, 20)), crs = sf::NA_crs_)
  expect_error(aoe_border(pts, straight_border(), width = 20),
               "must both have a CRS")
})

test_that("aoe_border validates widths and areas", {
  pts <- make_points(rbind(c(10, 20)))
  border <- straight_border()

  for (bad in list(-5, 0, NA_real_, Inf, c(1, 2), "a")) {
    expect_error(aoe_border(pts, border, width = bad),
                 "`width` must be a single positive number")
    expect_error(aoe_border(pts, border, area = bad),
                 "`area` must be a single positive number")
    expect_error(aoe_border(pts, border, width = 5, halo_area = bad),
                 "`halo_area` must be a single positive number")
  }
  expect_error(aoe_border(pts, border, width = 5, halo_width = -1),
               "`halo_width` must be a single non-negative number")
  expect_error(aoe_border(pts, border, width = 5, side_names = c("a", "a")),
               "`side_names`")
})

test_that("a halo width of zero gives core zones only", {
  pts <- make_points(rbind(c(10, 20), c(30, 10), c(50, 80)))
  result <- aoe_border(pts, straight_border(), width = 20, halo_width = 0)

  expect_equal(result$aoe_class, c("core", "core"))
  expect_equal(unname(zone_areas(result)[c("side1_halo", "side2_halo")]), c(0, 0))
})

test_that("aoe_border returns an empty result when no point is in the zones", {
  pts <- make_points(rbind(c(500, 500)))
  result <- aoe_border(pts, straight_border(), width = 20)

  expect_s3_class(result, "aoe_border_result")
  expect_equal(nrow(result), 0)
  expect_true(all(c("point_id", "side", "aoe_class") %in% names(result)))
})

test_that("sides follow a curved border", {
  pts <- make_points(rbind(
    c(50, 45),  # under the arch
    c(50, 55),  # above the arch
    c(10, 20),  # under the western flank
    c(3, 40)    # outside the western flank
  ))
  result <- aoe_border(pts, arch_border(), width = 8, halo_width = 4)

  expect_equal(result$side, c("side_2", "side_1", "side_2", "side_1"))
  expect_equal(result$aoe_class, c("core", "core", "core", "halo"))
})

test_that("the two sides of a curved border tile the buffer", {
  border <- arch_border()
  result <- aoe_border(make_points(rbind(c(50, 45))), border, width = 8, halo_width = 4)
  areas <- zone_areas(result)

  expect_equal(sum(areas), as.numeric(sf::st_area(sf::st_buffer(border, 12))),
               tolerance = 1e-8)
  # A strip on the outside of the arch is longer than the one on the inside
  expect_gt(areas[["side1_core"]], areas[["side2_core"]])
  expect_gt(areas[["side2_core"]], 0.8 * areas[["side1_core"]])
})

test_that("a location beyond a sharp turn lies on the outside of the turn", {
  # Left turn of almost 180 degrees at (100, 0)
  hairpin <- sf::st_sfc(sf::st_linestring(rbind(c(0, 0), c(100, 0), c(0, 4))), crs = 32631)
  pts <- make_points(rbind(
    c(105, 1),  # beyond the turn
    c(50, -5),  # right of the first leg
    c(50, 1),   # between the legs
    c(50, 8)    # right of the second leg
  ))
  result <- aoe_border(pts, hairpin, width = 10)

  expect_equal(result$side, c("side_2", "side_2", "side_1", "side_2"))
})

test_that("side_of_border uses the turn direction at a vertex", {
  left_turn <- list(list(xy = rbind(c(0, 0), c(100, 0), c(0, 4)), closed = FALSE))
  right_turn <- list(list(xy = rbind(c(0, 0), c(100, 0), c(0, -4)), closed = FALSE))

  expect_equal(side_of_border(rbind(c(105, 1), c(105, -1)), left_turn), c(2L, 2L))
  expect_equal(side_of_border(rbind(c(105, 1), c(105, -1)), right_turn), c(1L, 1L))
  # On the line itself counts as side 1
  expect_equal(side_of_border(rbind(c(50, 0)), left_turn), 1L)
})

test_that("each part of a multi-part border separates its own two sides", {
  border <- sf::st_sfc(sf::st_multilinestring(list(
    rbind(c(0, 0), c(40, 0)),
    rbind(c(40, 0), c(40, 40)),
    rbind(c(200, 0), c(260, 0))
  )), crs = 32631)
  pts <- make_points(rbind(c(20, 3), c(45, 20), c(230, -3), c(230, 3)))
  result <- aoe_border(pts, border, width = 10)

  expect_equal(result$side, c("side_1", "side_2", "side_2", "side_1"))
})

test_that("a closed border separates inside from outside", {
  theta <- seq(0, 2 * pi, length.out = 61)
  xy <- cbind(50 * cos(theta), 50 * sin(theta))
  xy[61, ] <- xy[1, ]
  ring <- sf::st_sfc(sf::st_linestring(xy), crs = 32631)
  pts <- make_points(rbind(c(45, 0), c(55, 0), c(-45, 0), c(-55, 0)))
  result <- aoe_border(pts, ring, width = 10)

  # Counter-clockwise travel has the inside on the left
  expect_equal(result$side, c("side_1", "side_2", "side_1", "side_2"))
})

test_that("area mode reaches the target area on side 1", {
  pts <- make_points(rbind(c(50, 45)))
  result <- aoe_border(pts, arch_border(), area = 1500, halo_area = 1000)
  areas <- zone_areas(result)

  expect_equal(areas[["side1_core"]], 1500, tolerance = 0.01)
  expect_equal(areas[["side1_halo"]], 1000, tolerance = 0.01)
})

test_that("bbox given as a named vector limits the zones", {
  pts <- make_points(rbind(c(10, 20), c(30, 10), c(80, 90)))
  result <- aoe_border(pts, straight_border(), width = 20,
                       bbox = c(xmin = 0, ymin = 0, xmax = 50, ymax = 50))

  expect_equal(result$point_id, c("1", "2"))
  bb <- sf::st_bbox(do.call(c, attr(result, "border_geometries")[2:5]))
  expect_lte(bb[["xmax"]], 50)
  expect_lte(bb[["ymax"]], 50)
})

test_that("aoe_border works on a geographic CRS", {
  border <- sf::st_sfc(sf::st_linestring(rbind(c(10, 45), c(11, 46), c(12, 46.2))), crs = 4326)
  pts <- make_points(rbind(c(10.5, 45.6), c(10.6, 45.5), c(11.5, 46.3)), crs = 4326)
  result <- aoe_border(pts, border, width = 20000)

  expect_equal(result$side, c("side_1", "side_2", "side_1"))
  expect_equal(result$aoe_class, c("core", "core", "halo"))
})

test_that("data.frame points are read in the border CRS", {
  df <- data.frame(x = c(10, 30), y = c(20, 10))
  result <- aoe_border(df, straight_border(), width = 20)

  expect_equal(result$side, c("side_1", "side_2"))
  expect_equal(sf::st_crs(result), sf::st_crs(32631))
})
