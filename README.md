# spec

Server spec check for AI Local Assistant (Windows). Open PowerShell and run:

```powershell
irm https://raw.githubusercontent.com/exaaxe/spec/main/s.ps1 | iex
```

Results print on screen and are saved to `spec_report.txt` in the current folder.
Run PowerShell as administrator to also check BitLocker and Secure Boot.
The script only reads hardware info. It does not collect computer name, user name, IP, MAC or serial numbers.
