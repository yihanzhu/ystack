# PRODUCT

`SPEC.md` says what the product does. Agents change neither `SPEC.md` nor this file, nor anything in `.github`.

- **Code:** Python 3.12 or newer, standard library only. Tests use `unittest` and need no network. Each test file is `tests/test_*.py`, directly in `tests`, which holds an `__init__.py`. CI does not run a test file with another name.
- **Checks:** commit, then run `bash .github/ci.sh`, and push only when it passes. One PR holds one commit on the current `main`.
- **Private:** this repository is public. No private detail of the owner goes into a file, a commit, a PR or an issue. Examples and tests use made-up data.
