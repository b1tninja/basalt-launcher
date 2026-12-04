# Setting up a PC

The **Setup** tab lists every step with a mark: a tick when it is done, a dot when it is next, a cross when something
stops Basalt. Nothing is installed until you press a step's button, which says first what it will do; long steps run in
their own window, which stays open with the result, and the tab checks again by itself when they end.

## The steps

1. **Graphics card and driver.** Basalt runs only on NVIDIA Blackwell cards (compute capability 12.0 or 12.1) with a
   driver from the R580 branch or newer. **Get the driver** opens NVIDIA's download page.
2. **Memory, CPU and disk.** The RAM, the CPU (Basalt needs AVX2) and the free space on the Basalt folder's drive.
3. **Basalt.** **Install Basalt** downloads the newest Windows release from
   [github.com/jesdga95/basalt](https://github.com/jesdga95/basalt/releases) into the Basalt folder, checks it against
   the SHA-256 GitHub publishes for it, and sets up its Python environment: uv (astral.sh) gets a 64-bit Python 3.12
   into the release's `.venv`, with Basalt's `requirements.txt` and NVIDIA's CUDA 13 runtime from pip
   (`nvidia-cuda-runtime`, `nvidia-cublas`). Nothing goes system-wide. **Update Basalt** installs a newer release beside
   the old one; **Repair** sets up the Python environment again.
4. **A model.** **Choose a model...** lists the models in Basalt's own catalog with their `.basalt` files on Hugging
   Face and their sizes. The one you pick downloads into the model files folder (resumable: run the step again after an
   interruption), is checked against the SHA-256 Hugging Face lists for it, and gets a config, `basalt-<name>.json`,
   in the Basalt folder.
5. **Continuous CLI (optional).** Continuous in a terminal, from the newest release of
   [b1tninja/continuous](https://github.com/b1tninja/continuous); it needs Node.js 22, which the step installs too.
6. **Shortcut.** Basalt Launcher on the desktop and in the Start menu.

## What goes where

| | |
| --- | --- |
| `<Basalt folder>\basalt-v<version>-windows-x64` | A Basalt release and its `.venv`. A new release goes beside the old one. |
| `<Basalt folder>\basalt-*.json` | The model configs, in Basalt's own format (`version: 2`), one model each. |
| `<Basalt folder>\logs` | Each server's console output (**Open server log**). |
| `<Basalt folder>\bench\results` | Each benchmark run: `basalt-bench`'s JSON, and the PC it ran on. |
| Model files folder | The `.basalt` files; `models` in the Basalt folder unless the Setup tab says otherwise. |
| `%LOCALAPPDATA%\Programs\basalt-launcher` | Basalt Launcher itself. |

A new config's port is the first free one from 8087, so it does not collide with Strata Launcher's servers (8080 up),
and its context starts at 131,072 tokens with int8 KV. Edit the file (**Open config**) to change them for good, or use
the Launch tab's overrides for one launch.

## Removing

- **A model:** select it and press **Remove model...**. Its config goes, and its `.basalt` file too unless another
  config uses it.
- **Basalt Launcher:** Settings > Apps > Basalt Launcher > Uninstall, or
  `& ([scriptblock]::Create((irm https://raw.githubusercontent.com/b1tninja/basalt-launcher/main/install.ps1))) -Uninstall`.
  Basalt, the models and the tools the Setup tab installed stay; delete the Basalt folder yourself to remove them.
