# Signicat ReadID AWS CodeArtifact Setup

Integrated NFC document scanning in the Wultra Digital Onboarding SDK is powered by the **Signicat ReadID** SDK (`readid.ui`). Signicat distributes this package through a private **AWS CodeArtifact** Swift package registry.

Before enabling the `ENABLE_NFC_SCANNING` Swift Package Manager trait, configure your development machine (or CI environment) to authenticate with Signicat's AWS CodeArtifact registry.

<!-- begin box info -->
When `ENABLE_NFC_SCANNING` is disabled (default), `readid.ui` is not linked into your application.
<!-- end -->

## Prerequisites

- **AWS CLI** installed on your machine. You can install it via Homebrew (`brew install awscli`) or from the [AWS CLI installation guide](https://docs.aws.amazon.com/cli/latest/userguide/getting-started-install.html).
- **AWS credentials** (`AWS Access Key ID` and `AWS Secret Access Key`) provided by Signicat during onboarding.

## 1. Configure AWS CLI (One-Time Setup)

Store the Signicat AWS credentials in a dedicated AWS CLI profile (so you do not overwrite your default AWS profile):

```bash
aws configure --profile signicat-readid
```

When prompted, enter:
- **AWS Access Key ID**: the access key ID provided by Signicat
- **AWS Secret Access Key**: the secret access key provided by Signicat
- **Default region name**: press `Enter` to leave the default (the region is passed explicitly in step 2)
- **Default output format**: press `Enter` to leave the default

The AWS CLI stores these settings in `~/.aws/config` and `~/.aws/credentials`.

## 2. Log in to AWS CodeArtifact

Authenticate Swift Package Manager with Signicat's `ios-ui-saas` repository. Because `aws codeartifact login --tool swift` must run inside a Swift package directory and Xcode app projects do not have a `Package.swift`, use a small helper folder outside your app repository:

```bash
mkdir -p ~/readid-codeartifact && cd ~/readid-codeartifact
[ -f Package.swift ] || swift package init --type empty

aws codeartifact login --tool swift \
  --profile signicat-readid \
  --domain readid \
  --domain-owner 101014119721 \
  --repository ios-ui-saas \
  --namespace readid \
  --region eu-west-1
```

This stores a temporary authorization token in your macOS login Keychain and writes registry configuration to the helper folder's `.swiftpm/configuration/registries.json`. Xcode does not read that helper file, so complete step 3 as well.

<!-- begin box warning -->
The AWS CodeArtifact authorization token expires after **12 hours**. Re-run step 2 whenever resolving packages fails with an authorization error (for example, on a clean cache, version bump, or CI build).
<!-- end -->

## 3. Configure the SwiftPM Registry for Xcode

Create `~/.swiftpm/configuration/registries.json` if it does not exist, or merge the `readid` entries into its existing `authentication` and `registries` objects:

```json
{
  "authentication" : {
    "readid-101014119721.d.codeartifact.eu-west-1.amazonaws.com" : {
      "loginAPIPath" : "/swift/ios-ui-saas/login",
      "type" : "token"
    }
  },
  "registries" : {
    "readid" : {
      "supportsAvailability" : false,
      "url" : "https://readid-101014119721.d.codeartifact.eu-west-1.amazonaws.com/swift/ios-ui-saas/"
    }
  },
  "version" : 1
}
```

Alternatively, for teams and CI, you can commit the `registries` block (with an empty `"authentication" : {}` object — `registries.json` never contains tokens) to `<YourApp>.xcodeproj/project.xcworkspace/xcshareddata/swiftpm/configuration/registries.json` so every workstation and CI runner picks up the `readid` scope automatically.

<!-- begin box info -->
Using the `"readid"` scope instead of `"[default]"` ensures that only `readid.*` packages are resolved through Signicat's CodeArtifact registry and does not interfere with other Swift package registries. Do not commit a `.swiftpm/configuration/registries.json` that uses the `"[default]"` scope.
<!-- end -->

If Xcode was open, **restart Xcode** after updating `registries.json`. The first time Xcode resolves `readid.ui`, enter your macOS password in the Keychain prompt and choose **Always Allow**.

## 4. CI / Automated Builds

In headless macOS CI environments, avoid storing the token in the macOS login Keychain — `xcodebuild` can hang indefinitely waiting for an interactive Keychain permission prompt. Instead, provide `AWS_ACCESS_KEY_ID` and `AWS_SECRET_ACCESS_KEY` as CI secrets, fetch the token with `aws codeartifact get-authorization-token`, write it to `~/.netrc` (`chmod 600`), ensure `~/.swiftpm/configuration/registries.json` configures the `readid` scope (step 3), and pass `-packageAuthorizationProvider netrc` to `xcodebuild`:

```bash
TOKEN=$(aws codeartifact get-authorization-token \
  --domain readid \
  --domain-owner 101014119721 \
  --region eu-west-1 \
  --query authorizationToken \
  --output text)

cat > ~/.netrc <<EOF
machine readid-101014119721.d.codeartifact.eu-west-1.amazonaws.com
login token
password ${TOKEN}
EOF
chmod 600 ~/.netrc
```

Tokens expire after 12 hours, so fetch a fresh token at the start of each CI job.

## Troubleshooting

- **Package not found or no Keychain prompt in Xcode**: Verify that `~/.swiftpm/configuration/registries.json` contains the ReadID host under `authentication` and the `readid` scope under `registries`, then restart Xcode.
- **`401` / `403` authorization errors**: The 12-hour token has expired — re-run step 2.
- **Additional help**: See the [AWS CodeArtifact Swift configuration](https://docs.aws.amazon.com/codeartifact/latest/ug/configure-swift.html) and [troubleshooting](https://docs.aws.amazon.com/codeartifact/latest/ug/swift-troubleshooting.html) guides.

## Read next

- [SDK Integration — Integrated NFC Document Scanning](SDK-Integration.md#integrated-nfc-document-scanning-enable_nfc_scanning)
