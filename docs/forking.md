# Forking

Everything that names a brand or a suite is in `Config/Hearth.xcconfig`:

- `HEARTH_APP_NAME` -- the name under the icon, and the `client_name` shown on a suite's consent page.
- `HEARTH_BUNDLE_ID` -- the bundle id. **Change it**: it is also the OAuth redirect scheme
  (`<bundle id>:/oauth2redirect`, lower-cased) the app registers with every suite, and the Keychain service.
- `HEARTH_DEFAULT_BASE_DOMAIN` -- the suite filled in on the onboarding screen (empty: the person types one).
- `HEARTH_ACCENT` -- `#rrggbb`; the tint used on the dark ground is the accent lifted towards white, on the light ground a little deeper.
- `HEARTH_SOURCE_URL` -- About's link and the registered `client_uri` (write `https:/$()/...`: `//` starts a
  comment in an xcconfig).

The icon is `App/Resources/Assets.xcassets/AppIcon.appiconset/icon-1024.png`. Then `xcodegen generate` (or edit the
committed project) and build. A suite needs hearthd 0.106.0 or newer (private-use redirect schemes) and
`features.login.oauth.registration` on (the default).

Publishing a fork to the App Store needs the paid Apple Developer Program, a signing identity, and -- for the https
connect link to open the app -- Associated Domains plus an `apple-app-site-association` file served by the suite.
