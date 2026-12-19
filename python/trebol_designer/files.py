"""The designer's window on the project: lists its .trb files, reads one and writes one back.

An ASGI app answering the three requests the designer makes (the same ones
server/api.js answers in Node, held to the same cases in test/conformance/):

    GET  /api/files.json          the project's .trb files
    GET  /api/file?path=          one file; PUT writes it back (?base= is the version read)
    GET  /api/package?name=       where a package's Trebol module is

No port is open: trebol_desktop hands the page's requests to this app in the
same process. Only a page of the designer may ask: requests carry the
X-Trebol-Dev header, and an Origin, when there is one, must be the app's own.
"""

import asyncio
import hashlib
import json
import os
import re
import tempfile
from urllib.parse import parse_qs

SKIP = {"node_modules", "dist", "_site", "_build"}
MOST = 4 * 1024 * 1024  # the largest file the designer writes, in bytes
_PACKAGE = re.compile(r"^(@[a-z0-9][\w.-]*/)?[a-z0-9][\w.-]*$", re.I)


def _hidden(part):
    return part.startswith(".") or part in SKIP


def _inside(path, root):
    return path == root or path.startswith(root + os.sep)


def file_of(root, name):
    """The path of the project file `name` names, or None when it is not a .trb
    file inside the project, outside hidden and skipped folders, links included."""
    if not isinstance(name, str) or name == "" or not name.endswith(".trb"):
        return None
    parts = name.split("/")
    if any(p in ("", "..") or _hidden(p) for p in parts):
        return None
    path = os.path.join(root, *parts)
    real_root = os.path.realpath(root)
    real_dir = os.path.realpath(os.path.dirname(path))
    if not _inside(real_dir, real_root) or not os.path.isdir(real_dir):
        return None
    real_file = os.path.realpath(path)
    if os.path.lexists(path) and not _inside(real_file, real_root):
        return None
    return path


def module_of(root, name):
    """A module file the designer may read, not write: a project file, or a
    .trb file of a package under the project's node_modules."""
    own = file_of(root, name)
    if own is not None:
        return own
    if not isinstance(name, str) or not name.endswith(".trb"):
        return None
    parts = name.split("/")
    if parts[0] != "node_modules" or len(parts) < 3:
        return None
    if any(p == "" or p.startswith(".") or p == "node_modules" for p in parts[1:]):
        return None
    return os.path.join(root, *parts)


def package_of(root, name):
    """The path from the project's folder of a package's Trebol module (the
    "trebol" of its package.json), or None."""
    if not isinstance(name, str) or not _PACKAGE.match(name):
        return None
    try:
        with open(os.path.join(root, "node_modules", *name.split("/"), "package.json"), encoding="utf-8") as f:
            main = json.load(f).get("trebol")
    except (OSError, ValueError, AttributeError):
        return None
    if not isinstance(main, str):
        return None
    path = "/".join(["node_modules", *name.split("/"), *[p for p in main.split("/") if p not in ("", ".")]])
    return path if module_of(root, path) is not None else None


def list_files(root):
    """Every .trb file of the project, as paths with / from its folder, in order."""
    out = []
    for dirpath, dirs, names in os.walk(root):
        dirs[:] = [d for d in dirs if not _hidden(d)]
        for n in names:
            path = os.path.join(dirpath, n)
            # links are not listed (a link may lead out of the project), as folders that are links are not walked
            if not _hidden(n) and n.endswith(".trb") and os.path.isfile(path) and not os.path.islink(path):
                out.append(os.path.relpath(path, root).replace(os.sep, "/"))
    return sorted(out)


def version_of(text):
    """The version of a file's text: the SHA-256 of its UTF-8 bytes, lowercase hex."""
    return hashlib.sha256(text.encode("utf-8")).hexdigest()


def _write_whole(path, text):
    """Writes all at once: into a file beside it, then renamed over it."""
    fd, tmp = tempfile.mkstemp(dir=os.path.dirname(path), suffix=".tmp")
    try:
        with os.fdopen(fd, "w", encoding="utf-8", newline="") as f:
            f.write(text)
        os.replace(tmp, path)
    except BaseException:
        try:
            os.remove(tmp)
        except OSError:
            pass
        raise


class _NotText:
    """What _read gives for a file that is not UTF-8."""


NOT_TEXT = _NotText()


def _read(path):
    """A file's text; None when it cannot be read, NOT_TEXT when it is not UTF-8."""
    try:
        with open(path, encoding="utf-8-sig", newline="") as f:
            return f.read()  # utf-8-sig drops a byte order mark, as the page does
    except UnicodeDecodeError:
        return NOT_TEXT
    except OSError:
        return None


def make_app(project):
    """The ASGI app serving the files of the project folder."""
    root = os.path.abspath(project)

    def trusted(scope, headers):
        if headers.get("x-trebol-dev") != "1":
            return False
        origin = headers.get("origin")
        host = headers.get("host", "")
        return origin is None or origin.endswith("://" + host)

    async def app(scope, receive, send):
        if scope["type"] == "lifespan":
            while True:
                m = await receive()
                await send({"type": m["type"] + ".complete"})
                if m["type"] == "lifespan.shutdown":
                    return
        if scope["type"] != "http":
            return

        async def reply(status, body, type="text/plain; charset=utf-8", **more):
            data = body.encode("utf-8")
            headers = [(b"content-type", type.encode()), (b"cache-control", b"no-store")]
            headers += [(k.encode(), v.encode()) for k, v in more.items()]
            await send({"type": "http.response.start", "status": status, "headers": headers})
            await send({"type": "http.response.body", "body": data})

        path = scope["path"]
        if path not in ("/api/files.json", "/api/file", "/api/package"):
            return await reply(404, "Not found.")
        headers = {k.decode("latin-1"): v.decode("latin-1") for k, v in scope["headers"]}
        if not trusted(scope, headers):
            return await reply(403, "Only the designer may ask for the files of the project.")
        method = scope["method"]
        query = {k: v[0] for k, v in parse_qs(scope["query_string"].decode("latin-1"), keep_blank_values=True).items()}
        loop = asyncio.get_running_loop()

        if path == "/api/files.json":
            if method != "GET":
                return await reply(405, "GET only")
            files = await loop.run_in_executor(None, list_files, root)
            return await reply(200, json.dumps({"name": os.path.basename(root), "files": files}), "application/json")
        if path == "/api/package":
            if method != "GET":
                return await reply(405, "GET only")
            found = await loop.run_in_executor(None, package_of, root, query.get("name"))
            return await reply(200, json.dumps({"path": found or ""}), "application/json")

        # a package's files are read, never written
        target = (module_of if method == "GET" else file_of)(root, query.get("path"))
        if target is None:
            return await reply(400, "Not a .trb file of the project.")
        if method == "GET":
            text = await loop.run_in_executor(None, _read, target)
            if text is NOT_TEXT:
                return await reply(400, "Not UTF-8 text.")
            if text is None:
                return await reply(404, "No such file.")
            return await reply(200, text, etag='"%s"' % version_of(text))
        if method != "PUT":
            return await reply(405, "GET or PUT only")
        body = b""
        while True:
            m = await receive()
            body += m.get("body", b"")
            if len(body) > MOST:
                return await reply(413, "Too big.")
            if not m.get("more_body"):
                break
        try:
            text = body.decode("utf-8-sig")  # a byte order mark is dropped
        except UnicodeDecodeError:
            return await reply(400, "Not UTF-8 text.")
        base = (query.get("base") or "").strip().lower() or None
        if base is not None:
            now = await loop.run_in_executor(None, _read, target)
            if now is NOT_TEXT:
                return await reply(412, "The file changed since it was read.")
            if now is None or version_of(now) != base:
                more = {} if now is None else {"etag": '"%s"' % version_of(now)}
                return await reply(412, "The file is gone." if now is None else "The file changed since it was read.", **more)
        try:
            await loop.run_in_executor(None, _write_whole, target, text)
        except OSError as e:
            return await reply(500, "Cannot write the file: %s." % (e.errno and os.strerror(e.errno) or e))
        return await reply(200, "Saved.", etag='"%s"' % version_of(text))

    return app
