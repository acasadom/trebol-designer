"""python3 python/tests/window.py — the designer in a real window, on a small project.

The designer lists the project's files through the file API of this process,
opens the first and shows its screen; the page reports its text. Exits 0 when
the project's name and the file's own title and text appear, 1 otherwise.
"""
import json, os, sys, tempfile, threading

HERE = os.path.dirname(os.path.abspath(__file__))
if not os.environ.get("TREBOL_INSTALLED"):  # TREBOL_INSTALLED=1: use the installed wheel, not this tree
    sys.path.insert(0, os.path.join(HERE, ".."))
try:
    import trebol_desktop  # noqa: F401
except ImportError:
    print("skipped: trebol-desktop is not installed (pip install trebol-desktop)")
    sys.exit(0)
import trebol_designer  # noqa: E402
from trebol_desktop import App  # noqa: E402
from trebol_designer.files import make_app  # noqa: E402

PAGE = r"""
(async () => {
  const want = ['designer-probe', 'Hello from the probe'];
  const t0 = Date.now();
  while (Date.now() - t0 < 30000) {
    const text = document.body.innerText;
    if (want.every(w => text.includes(w))) { window.__trebol_host('done', [true, text.slice(0, 300)]); return; }
    await new Promise(r => setTimeout(r, 200));
  }
  window.__trebol_host('done', [false, document.body.innerText.slice(0, 600)]);
})();
"""

with tempfile.TemporaryDirectory(prefix="designer-probe") as project:
    with open(os.path.join(project, "screen.trb"), "w") as f:
        f.write('Trebol [title: "probe"]\n\nview [text "Hello from the probe"]\n')
    app_dir = os.path.join(os.path.dirname(trebol_designer.__file__), "app")
    app = App(app_dir, asgi=make_app(project))
    app.init("addEventListener('load', () => {" + PAGE + "});")
    result = {}

    @app.expose
    def done(ok, text):
        result.update(ok=ok, text=text)
        app.quit()

    threading.Timer(60, app.quit).start()
    app.run()
    print(json.dumps(result), flush=True)
    os._exit(0 if result.get("ok") else 1)
