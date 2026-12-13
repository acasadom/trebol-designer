"""The Trebol designer in a native window: `trebol-designer [folder]`.

The designer's app (app/ of the trebol-designer repository, copied in by
python/sync-app.sh); its three file requests are answered by files.make_app
in this process, so no port is open.
"""

import os
import sys

__all__ = ["main", "run"]

USAGE = "usage: trebol-designer [folder]"


def run(project="."):
    from trebol_desktop import App

    from .files import make_app

    root = os.path.abspath(project)
    if not os.path.isdir(root):
        raise SystemExit("trebol-designer: no folder %s" % root)
    app_dir = os.path.join(os.path.dirname(os.path.abspath(__file__)), "app")
    if not os.path.isfile(os.path.join(app_dir, "app.trb")):
        raise SystemExit("trebol-designer: the designer's app is missing: run python/sync-app.sh")
    App(app_dir, title="Trebol designer - " + os.path.basename(root), width=1400, height=900,
        asgi=make_app(root)).run()


def main(argv=None):
    args = sys.argv[1:] if argv is None else argv
    if args in (["--version"], ["-v"]):
        from importlib.metadata import version

        print(version("trebol-designer"))
        return
    if len(args) > 1 or (args and args[0].startswith("-")):
        raise SystemExit(USAGE)
    run(args[0] if args else ".")
