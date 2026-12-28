# Changelog

## 2.0.34

`amber-lsp lookup --verify` now checks return types without starting the app.
Through 2.0.33, that check ran the app's entry file. If you used it, check
your application and worker logs for work that started at lookup time.

`amber routes` now lists every route that `config/routes.cr` declares. Through
2.0.33, it left out each `resources` line with `only:` or `except:`, which is
what `amber generate scaffold` writes, and it left the `namespace` out of the
paths. When a part can only be known by the running application, the route has a
note in the JSON output, and standard error names the line. Use
`amber routes --check` for the routes the application really draws.
