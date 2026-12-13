"""python3 python/tests/test_files.py — the file API, driven as an ASGI app (no window)."""
import asyncio, json, os, sys, tempfile, unittest

sys.path.insert(0, os.path.join(os.path.dirname(os.path.abspath(__file__)), ".."))
from trebol_designer.files import make_app, version_of  # noqa: E402

H = {"x-trebol-dev": "1", "host": "app"}


async def call(app, method, path, query="", body=b"", headers=H):
    out = {"status": None, "headers": {}, "body": b""}
    sent = [False]

    async def receive():
        if sent[0]:
            return {"type": "http.disconnect"}
        sent[0] = True
        return {"type": "http.request", "body": body, "more_body": False}

    async def send(m):
        if m["type"] == "http.response.start":
            out["status"] = m["status"]
            out["headers"] = {k.decode(): v.decode() for k, v in m["headers"]}
        elif m["type"] == "http.response.body":
            out["body"] += m["body"]

    scope = {"type": "http", "method": method, "path": path, "query_string": query.encode(),
             "headers": [(k.encode(), v.encode()) for k, v in headers.items()]}
    await app(scope, receive, send)
    return out


def run(c):
    return asyncio.run(c)


class Files(unittest.TestCase):
    def setUp(self):
        self.tmp = tempfile.TemporaryDirectory()
        self.root = os.path.realpath(self.tmp.name)
        for p, t in {"a.trb": "A", "sub/b.trb": "B", "x.txt": "no", ".hid/c.trb": "c", "node_modules/p/m.trb": "M",
                     "node_modules/p/package.json": '{"trebol": "m.trb"}'}.items():
            os.makedirs(os.path.dirname(os.path.join(self.root, p)), exist_ok=True)
            with open(os.path.join(self.root, p), "w") as f:
                f.write(t)
        self.app = make_app(self.root)

    def tearDown(self):
        self.tmp.cleanup()

    def test_lists(self):
        r = run(call(self.app, "GET", "/api/files.json"))
        self.assertEqual(json.loads(r["body"])["files"], ["a.trb", "sub/b.trb"])

    def test_refuses_names(self):
        for n in ["../a.trb", "x.txt", ".hid/c.trb", "node_modules/p/m.trb/../../../a.trb", ""]:
            r = run(call(self.app, "PUT", "/api/file", "path=" + n, b"z"))
            self.assertEqual(r["status"], 400, n)

    def test_read_write(self):
        r = run(call(self.app, "GET", "/api/file", "path=sub/b.trb"))
        self.assertEqual((r["status"], r["body"], r["headers"]["etag"]), (200, b"B", '"%s"' % version_of("B")))
        r = run(call(self.app, "PUT", "/api/file", "path=sub/b.trb", "héllo\r\n".encode()))
        self.assertEqual(r["status"], 200)
        self.assertEqual(open(os.path.join(self.root, "sub/b.trb"), "rb").read(), "héllo\r\n".encode())
        self.assertEqual(run(call(self.app, "GET", "/api/file", "path=nope.trb"))["status"], 404)

    def test_only_designer(self):
        self.assertEqual(run(call(self.app, "GET", "/api/files.json", headers={"host": "app"}))["status"], 403)
        self.assertEqual(run(call(self.app, "GET", "/api/files.json", headers={**H, "origin": "https://evil.example"}))["status"], 403)
        self.assertEqual(run(call(self.app, "GET", "/api/files.json", headers={**H, "origin": "trebol://app"}))["status"], 200)

    def test_base(self):
        v = version_of("A")
        r = run(call(self.app, "PUT", "/api/file", "path=a.trb&base=" + "0" * 64, b"new"))
        self.assertEqual(r["status"], 412)
        self.assertEqual(r["headers"]["etag"], '"%s"' % v)
        self.assertEqual(open(os.path.join(self.root, "a.trb")).read(), "A")
        r = run(call(self.app, "PUT", "/api/file", "path=a.trb&base=" + v.upper(), b"new"))
        self.assertEqual(r["status"], 200)
        os.remove(os.path.join(self.root, "a.trb"))
        self.assertEqual(run(call(self.app, "PUT", "/api/file", "path=a.trb&base=" + v, b"x"))["status"], 412)

    def test_package(self):
        r = run(call(self.app, "GET", "/api/package", "name=p"))
        self.assertEqual(json.loads(r["body"]), {"path": "node_modules/p/m.trb"})
        self.assertEqual(run(call(self.app, "GET", "/api/file", "path=node_modules/p/m.trb"))["body"], b"M")
        self.assertEqual(run(call(self.app, "PUT", "/api/file", "path=node_modules/p/m.trb", b"z"))["status"], 400)
        self.assertEqual(json.loads(run(call(self.app, "GET", "/api/package", "name=../x"))["body"]), {"path": ""})

    @unittest.skipIf(os.name == "nt", "a folder's mode does not stop writes on Windows")
    def test_unwritable(self):
        os.chmod(os.path.join(self.root, "sub"), 0o500)
        try:
            r = run(call(self.app, "PUT", "/api/file", "path=sub/b.trb", b"z"))
            if os.geteuid() != 0:
                self.assertEqual(r["status"], 500)
                self.assertEqual(sorted(os.listdir(os.path.join(self.root, "sub"))), ["b.trb"])
        finally:
            os.chmod(os.path.join(self.root, "sub"), 0o700)

    def test_too_big(self):
        self.assertEqual(run(call(self.app, "PUT", "/api/file", "path=a.trb", b"x" * (4 * 1024 * 1024 + 1)))["status"], 413)


if __name__ == "__main__":
    unittest.main()
