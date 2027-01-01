# Windows 11 Pro PowerShell Guide — Pushing FinalCam to GitHub

Use these beginner-friendly PowerShell commands on Windows 11 Pro to extract the FinalCam project ZIP and push it to `https://github.com/mindgrind48-hash/finalcam`.

## One-Time Setup (Only Needed Once)
1. Install **Git for Windows** if not already installed:
   ```powershell
   winget install --id Git.Git -e --source winget
   ```
2. Configure your Git name and email (replace with your details):
   ```powershell
   git config --global user.name "mindgrind48-hash"
   git config --global user.email "your-email@example.com"
   ```

## Push the Phase 1 Package to GitHub
1. Open **PowerShell** and navigate to your project folder (or create one):
   ```powershell
   mkdir C:\Projects\finalcam -Force
   cd C:\Projects\finalcam
   ```
2. Extract the downloaded ZIP (e.g., `FinalCam_Phase1_Research.zip`) directly into `C:\Projects\finalcam`:
   ```powershell
   Expand-Archive -Path "$env:USERPROFILE\Downloads\FinalCam_Phase1_Research.zip" -DestinationPath "C:\Projects\finalcam" -Force
   ```
3. Initialize Git (skip `git init` if you already cloned the repo) and connect to your GitHub repository:
   ```powershell
   git init -b main
   git remote remove origin 2>$null
   git remote add origin https://github.com/mindgrind48-hash/finalcam.git
   ```
4. Check which files will be committed:
   ```powershell
   git status
   ```
5. Stage, commit, and push to GitHub:
   ```powershell
   git add .
   git commit -m "Phase 1: Complete research dossier, model licensing audit, and project plan"
   git push -u origin main
   ```
   *(If GitHub prompts for authentication, sign in via the browser window opened by Git Credential Manager.)*
