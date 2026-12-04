# Troubleshooting

**"Windows protected your PC" when opening the setup file.** The file is not code-signed, so SmartScreen does not know
it. Choose **More info › Run anyway**, or use the one-line install in PowerShell instead. The setup file only runs that
same line.

**A setup step failed.** Its window stays open with the reason, and the Setup tab's status line repeats it and offers the
step again. Each window's full output is in `%TEMP%\basalt-launcher\setup-<step>.log`. A model download that stopped
continues where it left off when you run the step again.

**The Basalt step says the Python environment or CUDA runtime is missing.** Press **Repair**. Basalt's server runs on
the Python in its release's `.venv`, and `basalt.exe` needs `cudart64_13.dll` and `cublas64_13.dll` from that `.venv`.

**"Port N is in use".** Another server holds the config's port; Basalt would end at once. Stop that one, or give the
config another `server.port` (**Open config**).

**The server window closes, or the model never loads.** **Open server log** shows the server's own output. Basalt ends
when it cannot load the model; the usual reasons are a model too big for the VRAM with the context asked for (lower
**Max context**, or use int8 or nvfp4 KV) or not enough RAM for a mixture-of-experts model's experts. Basalt's engine
log is named in the server log (`[server] engine log: ...`).

**A benchmark ends with no results.** The Benchmark tab shows `basalt-bench`'s own output; its engine log is named on its
first line.

**The window does not open.** Run it from PowerShell to see the error:

```powershell
powershell -STA -ExecutionPolicy Bypass -File "$env:LOCALAPPDATA\Programs\basalt-launcher\basalt-launcher.ps1"
```

Still stuck? [Open an issue](https://github.com/b1tninja/basalt-launcher/issues) with the error and the log.
