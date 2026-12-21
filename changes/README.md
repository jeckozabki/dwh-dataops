# Feature records

Every feature branch carries one record here, `changes/<slug>.toml`. The slug is the branch name without `feature/`, with `/` replaced by `-`. One file per feature means parallel features never conflict on it (brief §9.5).

The pipeline:
- requires the record on every `feature/*` branch, and validates all records (`make feature-records`);
- builds the release notes and the release cut check from them (`make release-cut-check RELEASE=X.Y`).

Records travel with their branch, so the records on `develop` are the merged features. At a release cut they are collected into the release notes and removed.

```toml
feature        = "feature/123-product-model"            # the branch
title          = "Product model name on DimProduct and vInternetSales"
target_release = "0.4"                                  # "X.Y", or "unscheduled"
notes          = "One line for the release notes."
held_reason    = "Waits for the reporting team"         # optional: why it is held

[[dependencies]]                                        # optional, repeatable
kind = "team"                                           # "team" or "feature"
name = "Reporting team"                                 # or a feature/* branch
date = 2027-01-15                                       # optional: the agreed date
note = "Adopts the new view columns"                    # optional
```

**Rules**
- Merge a feature only when its target release is the next one to be cut. Until then the branch is held (brief §9.5).
- Never merge a feature in order to revert it on a release branch.
