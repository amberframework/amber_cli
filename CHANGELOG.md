# Changelog

## 2.0.34

`amber-lsp lookup --verify` now checks return types without starting the app.
Through 2.0.33, that check ran the app's entry file. If you used it, check
your application and worker logs for work that started at lookup time.

New games (`amber new --type game`) use Amber Game Kit 0.1.5. Its toolchain
steps work again after Homebrew moves past a library version the kit locks.
