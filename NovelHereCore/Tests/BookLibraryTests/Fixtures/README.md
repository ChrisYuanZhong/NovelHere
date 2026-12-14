Small fixtures the BookLibrary tests read (generated, never copyrighted books).

- `sample.mobi`: a MOBI 6 book, and `sample.azw3`: a KF8 (AZW3) book, both written by the
  MOBIImport tests' own writer (`Fixtures.mobi6` and `Fixtures.kf8` in
  `Tests/MOBIImportTests/MOBITestSupport.swift`, with the sample text, pictures and
  stylesheet of `BookFixtures.swift`). The library's tests import them end to end; the
  writer lives in another test target, so its output is kept here.

- `ZhuZiqingEssays.epub` is the former Chinese sample, preserved for the exact Chinese search snippet regressions.
