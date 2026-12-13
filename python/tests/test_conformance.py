"""python3 python/tests/test_conformance.py — the cases of test/conformance/ against the ASGI app."""
import base64, json, os, shutil, sys, tempfile, unittest

HERE = os.path.dirname(os.path.abspath(__file__))
sys.path.insert(0, HERE)
sys.path.insert(0, os.path.join(HERE, ".."))
from trebol_designer.files import make_app  # noqa: E402
from test_files import call, run  # noqa: E402

with open(os.path.join(HERE, "..", "..", "test", "conformance", "cases.json"), encoding="utf-8") as f:
    SPEC = json.load(f)


def data(content):
    if isinstance(content, str):
        return content.encode("utf-8")
    if "base64" in content:
        return base64.b64decode(content["base64"])
    return (content["repeat"] * content["times"]).encode("utf-8")


def plant(root, files):
    for name, content in files.items():
        path = os.path.join(root, *name.split("/"))
        os.makedirs(os.path.dirname(path), exist_ok=True)
        with open(path, "wb") as f:
            f.write(data(content))


class Conformance(unittest.TestCase):
    def check(self, case):
        base = os.path.realpath(tempfile.mkdtemp(prefix="trebol-conformance-"))
        self.addCleanup(shutil.rmtree, base, True)
        root = os.path.join(base, SPEC["folder"])
        outside = os.path.join(base, "outside")
        plant(root, SPEC["project"])
        plant(outside, SPEC["outside"])
        plant(root, case.get("setup", {}))
        try:
            for name, to in SPEC["links"].items():
                os.symlink(os.path.join(outside, to) if to else outside, os.path.join(root, name))
        except OSError:
            if case.get("links"):
                self.skipTest("this system cannot make links")
        r = case["request"]
        body = data(r["body"]) if "body" in r else b""
        got = run(call(make_app(root), r["method"], r["path"], r.get("query", ""), body, r.get("headers", SPEC["headers"])))
        text = got["body"].decode("utf-8")
        self.assertEqual(got["status"], case["status"], text)
        for k, v in case.get("headers", {}).items():
            self.assertEqual(got["headers"].get(k), v, k)
        if "body" in case:
            self.assertEqual(text, case["body"])
        if "json" in case:
            self.assertEqual(json.loads(text), case["json"])
        for name, content in case.get("files", {}).items():
            path = os.path.join(root, *name.split("/"))
            if content is None:
                self.assertFalse(os.path.exists(path), name)
            else:
                with open(path, "rb") as f:
                    self.assertEqual(f.read(), data(content), name)
        left = [os.path.join(d, n) for d, _, ns in os.walk(root) for n in ns if n.endswith(".tmp")]
        self.assertEqual(left, [])


def _case_test(case):
    return lambda self: self.check(case)


for i, c in enumerate(SPEC["cases"]):
    setattr(Conformance, "test_%02d_%s" % (i, "_".join(c["name"].split())[:60]), _case_test(c))


if __name__ == "__main__":
    unittest.main()
