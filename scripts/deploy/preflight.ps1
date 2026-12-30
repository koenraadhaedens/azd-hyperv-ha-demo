$ErrorActionPreference = 'Stop'
Write-Error 'Deployment blocked: the lab is not end-to-end automated or runtime validated. Read docs/networking.md and docs/deployment.md before proceeding.'
exit 1
