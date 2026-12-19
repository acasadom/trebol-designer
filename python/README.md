# trebol-designer

The visual designer of [Trebol](https://trebol-lang.com/), in a native window. It lays out the screens of a Trebol
project with the mouse and writes the code back as you would write it.

![The designer: structure, preview, code and properties of a Trebol screen](https://raw.githubusercontent.com/acasadom/trebol-designer/main/docs/designer/img/screen.png)

    pip install trebol-designer
    trebol-designer path/to/project

It is pure Python (one wheel for every system) and depends on `trebol-desktop`.

- [Design with the mouse](https://trebol-lang.com/docs/designer/01-the-window.html): the tutorial.
- [Trebol Desktop](https://trebol-lang.com/docs/desktop/01-a-window.html): the window it runs in.
- Source: <https://github.com/acasadom/trebol-designer> (the same designer runs with `npx trebol-designer`).

## License

Apache-2.0, see `LICENSE`. The designer's editor includes [CodeMirror](https://codemirror.net/) (MIT) and its
graph layout [elkjs](https://github.com/kieler/elkjs) (EPL-2.0 OR GPL-3.0-or-later); their notices are at the top
and the end of `trebol_designer/app/machine-graph.js` and `elk-worker.js`.
