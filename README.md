# Main Hub for macOS

This checkout contains the native Main Hub app and its Python bridge. It uses
the sibling experiments checkout for run records, pipeline code, and the locked
Pixi hub environment.

```text
dunlop_lab_personal/
├── experiments/
└── main-hub/
```

## Build and open

Use Apple Silicon macOS 14 or later with the Xcode command-line tools. Install
the hub environment from the experiments checkout, then build the app here.

```sh
cd ../experiments
pixi install -e hub --locked
cd ../main-hub
bash build.sh
open ".build/Main Hub.app"
```

Choose the experiments checkout with **Open Workspace** when opening the app
for the first time. Select the folder containing `experiment_data/` and the
Pixi environment. The app remembers the selected workspace.

## Test

```sh
bash test.sh
```

Set `MAIN_HUB_EXPERIMENTS` to the experiments checkout path if the projects are
in different folders. The tests use temporary workspaces and the shared
experiment services.

The `main-hub` branch of the experiments remote publishes this checkout. The
`main` branch publishes the experiment pipelines and the Marimo notebook.
