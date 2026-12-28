# Changelog

## 2.0.34

`amber-lsp lookup --verify` now checks return types without starting the app.
Through 2.0.33, that check ran the app's entry file. If you used it, check
your application and worker logs for work that started at lookup time.

A new app and the code from `amber generate` pass `amber-lsp check --all`.
Generated actions declare `: String | Int32 | Nil`, which still holds after you
add a redirect or `halt!`. Jobs and channels declare `: Nil`, and the generated
specs call the job, the three channel hooks and the account's password methods.
Files you generated earlier stay as they are; add the same types to them.
`amber/action-return-type` accepts an action that returns the document from
`Amber::Schema::OpenAPI.generate`.
