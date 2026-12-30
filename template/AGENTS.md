# PRODUCT

`SPEC.md` says what the product does. `SPEC.md`, this file and `.github` change only in the PR of a new spec, which the owner approves. Each other PR leaves them as they are.

- **Code:** Python 3.12 or newer, standard library only. Tests use `unittest` and need no network. Each test file is `tests/test_NAME.py`, directly in `tests`, which holds an `__init__.py`. NAME has only letters, digits and `_`. CI skips a test file with another name and does not say so.
- **Checks:** commit, then run `bash .github/ci.sh`, and push only when it passes. One PR holds one commit on the current `main`.
- **Private:** this repository is public. No private detail of the owner goes into a file, a commit, a PR or an issue. Examples and tests use made-up data.
