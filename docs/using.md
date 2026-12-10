# Using Basalt Launcher

The list at the top shows every model config in the Basalt folder (`basalt-*.json`) with its model file, size, context,
KV format, port and live server status. Select one to launch it, or several to benchmark them in turn.

## Launch

**Start server** runs `basalt.exe serve --config <the config>` in a window of its own (minimized by default) with the
CUDA 13 runtime from Basalt's `.venv` on its PATH. Its output goes to `logs\<config>.log` in the Basalt folder, which
**Open server log** shows and follows; when the server ends with an error, its window shows the end of the log and
waits. **Stop server** stops that model's server only: one on its port that answers for another model is left alone.

The **Server** column follows the server's `/health`: starting, loading with Basalt's own percentage, ready with its
context, and while a model runs the share of drafted tokens it accepted (from `basalt_draft_tokens_total` and
`basalt_draft_tokens_accepted_total`).

The overrides apply to one launch; the config file is not changed:

- **Max context** (`max-context`): the longest conversation the server takes. The hint shows the KV cache it sets aside
  on the GPU (Qwen3.8-27B: 33 KiB per position with int8 KV, 64 with fp16, 18 with nvfp4; Qwen4-35B-A3B: about 10 KiB
  with int8, 20 with fp16, from its 10 attention layers; it has no nvfp4 KV).

A config whose model file name contains `Qwen4` starts with a Basalt build from a `basalt-main-*` folder in the Basalt
folder (a source build of the main branch, which no release includes yet) when there is one, and the CUDA Toolkit 13
runtime. It uses the newest release's `.venv` for the Python server. Other models keep using the newest release.
- **Draft depth** (`spec`): tokens the drafter proposes per check; 0 turns drafting off. Answers are the same either way.
- **VRAM reserve MiB** (`vram-reserve-mib`): GPU memory Basalt leaves for other programs (its default 700, at least 256
  on Windows).
- **Shorten an answer that would not fit** (`fit-max-tokens`).

## Uncensored variants (optional, nothing included)

**Uncensored variant...** makes a copy of the selected model's config, `basalt-<name>-uncensored.json`, with its own alias and
port, that runs a control vector: a small GGUF file of one direction per layer that stops the model declining requests. The
original config is not changed, and nothing here ships a vector or fetches one.

Which vectors there are, and for which models, is written in `manifest.json` in the **Control vectors** folder (Setup tab; by
default `control-vectors` on the Basalt folder's drive, else beside the model files). Strata Launcher reads the same folder
and manifest. A vector is offered only when all of these hold:

- the manifest entry is complete and the file is in the folder with the SHA-256 sum the manifest gives (a file that does not
  match is never used);
- the model's hidden size and layer count, told from its `.basalt` file name, both equal the entry's (Qwen4-35B-A3B is 2048 wide
  with 40 layers, Flash-Next 2560 with 48), and the vector's layers are inside the model's;
- the entry names a `measured_on` row for engine `basalt` whose model and quant words are in the file name. A model whose shape
  or weights cannot be told gets nothing;
- the file name does not say NVIDIA or FP4-Local. That refusal is in the launcher, not the manifest: NVIDIA's licence does not
  allow bypassing the model's safety guardrails, and a manifest can add refusals but never remove one.

The confirmation shows what was measured and what was not. Removing refusals removes a safety behaviour: you are responsible
for what the model writes with it on. On Basalt's Qwen4 path a vector is on for every request, so the variant is its own config.

## Coding with Continuous

**Open VS Code** installs [Continuous](https://github.com/b1tninja/continuous) from the VS Code Marketplace when it is
missing, writes `basalt.yaml` in Continuous's configs folder for the selected model (a plan and an act model with their
thinking levels, and Tab autocomplete), starts the server when needed, and opens VS Code in the project folder once the
model has loaded. In Continuous, pick the **Basalt** config. **Open Continuous CLI** does the same in a terminal.

## Benchmark and Results

**Run benchmark** runs Basalt's `basalt-bench` on each selected model in turn: the three decode tests (conv, struct,
prose), the prompt depths you choose, and the repetitions, with `--seed 1` so runs compare. It starts its own engine
with the config's KV format, draft depth and VRAM reserve (or the overrides), so a server running for that model is
stopped first. Each run goes to `bench\results\<time>-<model>` with `basalt-bench`'s JSON, the PC it ran on and the
arguments it had.

**Results** lists every run: the tok/s of each decode test, the share of drafts accepted, the prompt reading speed at
each depth and the PC. Select one for the details, or two for **Compare two selected**.

## Command line

```powershell
powershell -STA -ExecutionPolicy Bypass -File basalt-launcher.ps1 [-BasaltHome <folder>] [-FirstRun]
```

`-FirstRun` opens on the Setup tab.
