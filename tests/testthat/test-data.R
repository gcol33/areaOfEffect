test_that("country_halos follow the rows of countries", {
  expect_identical(names(country_halos), countries$iso3)
})


test_that("a shared ISO3 code selects the halo of the sovereign state", {
  shared <- unique(countries$iso3[duplicated(countries$iso3)])
  expect_true(all(c("FRA", "BRA", "KAZ", "AUS") %in% shared))

  for (iso3 in shared) {
    state <- match(get_country(iso3)$name, countries$name)
    expect_identical(country_halos[[iso3]], country_halos[[state]], info = iso3)
  }
})
