# The designer's file API, case by case

The designer's page asks its backend for the project's files with three requests (`/api/files.json`,
`/api/file`, `/api/package`). Three backends answer them: Node.js (`server/api.js`), Python
(`python/trebol_designer/files.py`) and Zig (`zig/src/api.zig`). `cases.json` holds what each must answer, and
each backend's tests run every case:

    npm test                                  # test/conformance.test.js
    python -m unittest discover python/tests  # python/tests/test_conformance.py
    cd zig && zig build test                  # zig/src/conformance.zig

## The file

- `folder`: the name of the project's folder (the `name` of `/api/files.json`).
- `project`: the project's files, path (with `/`) to content. A content is a string (UTF-8 text) or
  `{"base64": "..."}` for any bytes.
- `outside`: files of a second folder, beside the project, that the project must never reach.
- `links`: symbolic links made in the project, name to a path in `outside` (`""` is the folder itself).
  Cases marked `"links": true` need them; a runner on a system that cannot make links skips those cases.
- `headers`: the headers of every request that does not give its own. Names are lowercase. The page's host
  is `designer`, as in a window at `trebol://designer/`.
- `cases`: each one runs on a fresh copy of the project:
  - `setup`: more files for this case only, as in `project`.
  - `request`: `method`, `path`, `query` (the text after `?`, encoded as a page sends it), `headers` (all of
    them, replacing the common ones) and `body`: a string, `{"base64": "..."}`, or `{"repeat": "a", "times": n}`
    for a large one.
  - `status`: the answer's status.
  - `headers`: headers the answer must have, with these values (others may come too).
  - `body`: the answer's whole body, as text; or `json`: the body read as JSON, equal to this value.
  - `files`: files of the project afterwards, path to content, `null` for a file that must not be there.

After every case no `.tmp` file may be left in the project: a write is whole or nothing.
