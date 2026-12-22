# Build Farsill with GitHub Actions

Use a new, empty private GitHub repository. A macOS runner uses GitHub Actions minutes. Check your GitHub billing allowance before running.

## Start the build

Download and extract Farsill-GitHub-Actions.zip. In the extracted folder, open a terminal where you see Farsill.xcodeproj. With Git installed and authenticated for GitHub, replace YOUR-ACCOUNT and YOUR-REPO below with your own names and run the following commands.

```sh
git init -b main
git add .
git commit -m "Build Farsill for iPhone"
git remote add origin https://github.com/YOUR-ACCOUNT/YOUR-REPO.git
git push -u origin main
```

This includes the hidden .github/workflows/ios.yml. If you use GitHub Desktop instead, create a local repository in the extracted folder, commit the contents including .github, then publish privately. GitHub needs the extracted project files at the repository root. Uploading the ZIP alone will not trigger a build.

1. In GitHub, open **Actions → Build Farsill for iPhone**. The initial push to main starts the build. If needed, enable Actions, then use **Run workflow** on the main branch.
2. Open the run. Check **Compile Release for physical iPhones** if the run fails. The workflow also saves an xcode-logs artifact for compiler failures.
3. On success download **Farsill-iPhone-unsigned** under Artifacts. Unzip the downloaded archive once to obtain **Farsill-unsigned.ipa**. Artifacts are retained for seven days.

## Sign locally and test

GitHub compiles an ARM64 iPhone build. iOS requires signing before launch. No Apple credentials, certificates or private keys are needed in GitHub.

One option on Windows or macOS is [AltStore Classic](https://altstore.io/). Follow its official instructions to install AltServer and AltStore Classic, pair and trust your iPhone, and enable Developer Mode when prompted. Transfer the IPA to Files on your iPhone. With AltServer running and reachable, open **AltStore Classic → My Apps → +** and select the IPA. Follow the local signing prompts. Free personal signing typically needs renewal every seven days.

Open Farsill on an iPhone running iOS 18 or newer and allow the camera. Draw a frame around a distant landmark, pan toward the yellow box and pause when centered. Check the zoom, press the shutter, choose a look and save. The camera does not fire automatically. The browser practice demo is separate.

The workflow has been linted and its packaging logic checked with fixtures. A successful GitHub run is required to validate Xcode compilation.
