<p align="center"><img src="assets/logo.png" alt="Basalt Launcher" width="128"></p>

# Basalt Launcher

A Windows app for [Basalt](https://github.com/jesdga95/basalt), the local inference engine for NVIDIA Blackwell
graphics cards. It installs Basalt and its models, starts and stops their servers, benchmarks them, and opens VS Code
with [Continuous](https://github.com/b1tninja/continuous) on a running model. It is a sibling of
[Strata Launcher](https://github.com/b1tninja/strata-launcher), and both can run on the same PC.

## Install

**[Download basalt-launcher-setup.cmd](https://github.com/b1tninja/basalt-launcher/releases/latest/download/basalt-launcher-setup.cmd)**
and double-click it, or run this in PowerShell:

```powershell
irm https://raw.githubusercontent.com/b1tninja/basalt-launcher/main/install.ps1 | iex
```

It needs no administrator rights. It goes to `%LOCALAPPDATA%\Programs\basalt-launcher`, with shortcuts in the Start
menu and on the desktop, and opens on its **Setup** tab on a new PC.

## What it needs

- Windows 10 1903 or newer, x64.
- An NVIDIA Blackwell graphics card (compute capability 12.0: RTX 50 series, RTX PRO Blackwell) with a driver from
  the R580 branch or newer. Basalt runs on nothing older.
- Disk space for the models: 14-26 GB for the dense and small models, 70-430 GB for the big mixture-of-experts ones.

The Setup tab gets the rest: Basalt's Windows release (checked against the SHA-256 GitHub publishes), a Python
environment for its server and NVIDIA's CUDA 13 runtime (both from uv and pip, nothing system-wide), the models from
Basalt's own catalog, and the Continuous CLI.

## What it does

| Tab | |
| --- | --- |
| **Launch** | Start and stop the selected model's server (only that one), with per-launch overrides for the context, draft depth and VRAM reserve. Open the web UI, the server log, the config. **Open VS Code** and **Open Continuous CLI** point Continuous at the running model. |
| **Benchmark** | Runs Basalt's `basalt-bench` on one or several models: the decode tests (conv, struct, prose) and the prompt depths you choose, with a fixed seed. |
| **Results** | Every run in a table, with the PC it ran on; compare two side by side. |
| **Setup** | The graphics card and driver, Basalt itself (install, update, repair), the models, the Continuous CLI and the shortcuts. |
| **PC** | RAM speed, the GPU's PCIe link and the model drive, which set the speed of a model whose experts live in RAM. |

More in [Using Basalt Launcher](docs/using.md), [Setting up a PC](docs/setup.md) and
[Troubleshooting](docs/troubleshooting.md).

## Measured

An RTX 5090 (600 W), Basalt 0.6.2, Qwen3.8-27B QUASAR-NVFP4 with int8 KV, one `basalt-bench` run from the Benchmark tab:
conv 237 tok/s, struct 740 tok/s, prose 176 tok/s (32-86% of drafts accepted), and a 16K-token prompt read at
15,655 tok/s. The model loads in about 13 seconds.

## Not affiliated

Basalt Launcher is not part of Basalt and is not made by its authors. Basalt is MIT-licensed, by jesdga95.
