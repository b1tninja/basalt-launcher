# Contributing

Basalt Launcher is one Windows PowerShell 5.1 script with a WPF window (`basalt-launcher.ps1`), its installer
(`install.ps1`) and the setup file that runs it (`basalt-launcher-setup.cmd`). It needs nothing but Windows.

- **Windows PowerShell 5.1**, not PowerShell 7: it is what every Windows has. No `??`, `?.`, ternaries or `&&`.
- **Files written for other programs** (configs, JSON) are UTF-8 without a byte-order mark:
  `[IO.File]::WriteAllText($path, $text, (New-Object Text.UTF8Encoding $false))`. Windows PowerShell's `Set-Content
  -Encoding utf8` adds one.
- **Only the selected model's server** is started or stopped; a server on the same port for another model is left alone.
- **Nothing is installed without asking**: each Setup step says what it will do first, and downloads are checked against
  a published SHA-256 when there is one.
- Much of the script is shared with [Strata Launcher](https://github.com/b1tninja/strata-launcher) (the section marked
  "shared with Strata Launcher"): a fix there is often one here too.

## Tests

```powershell
powershell -NoProfile -ExecutionPolicy Bypass -File tests\basalt-tests.ps1
```

They pull the real functions out of the script and drive them with stubs, so they need neither Basalt nor a graphics
card. Changes to starting, stopping or benchmarking a server want a run against a real Basalt as well.
