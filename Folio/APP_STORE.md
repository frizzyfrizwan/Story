# Folio on the App Store

How Folio goes from this repo to a live App Store listing. Most of it is automated; the steps marked **you** need the Apple account holder in App Store Connect.

## What's automated

| Step | How |
|---|---|
| Build, unit tests and UI tests on every change | `.github/workflows/ios.yml` (iPhone and iPad simulators; screenshots committed to `Folio/Screenshots/{iPhone,iPad}`) |
| Archive, sign and upload to TestFlight | `.github/workflows/testflight.yml` on every push to `master` that touches `Folio/` |
| App price (Free) and the two in-app purchases with prices, the 1-week trial, availability and review screenshots | `Folio/fastlane/asc_products.py`, run by the App Store workflow |
| Listing text, keywords, URLs, categories, review notes and framed screenshots | `Folio/fastlane/metadata`, `Folio/fastlane/frame_screenshots.py` and `Fastfile`, run by `.github/workflows/appstore-folio.yml` (Actions › App Store listing (Folio) › Run workflow) |
| Privacy policy and support pages | `Folio/site`, published by `.github/workflows/pages.yml` to https://frizzyfrizwan.github.io/Story/folio/ |

All of it uses the repository secrets `APPLE_TEAM_ID`, `ASC_KEY_ID`, `ASC_ISSUER_ID` and `ASC_API_KEY_P8` (an App Store Connect API key with the Admin role).

## In-app purchases

| Product | ID | Type | Price |
|---|---|---|---|
| Folio Pro (Yearly) | `com.faisalrizwan.folio.pro.yearly` | Auto-renewable subscription, group "Folio Pro" | $19.99/year, 1-week free trial |
| Folio Pro (Lifetime) | `com.faisalrizwan.folio.pro.lifetime` | Non-consumable | $29.99 |

## Steps only you can do (App Store Connect)

1. **Agreements.** Business › Agreements: the **Paid Apps** agreement must be Active, with banking and tax filled in. In-app purchases can't be sold, or submitted, without it.
2. **App Privacy.** App Store tab › App Privacy › Get Started › "No, we do not collect data from this app". Publish.
3. **Age rating.** App Information › Age Rating › answer every question "None" / "No". Result: 4+.
4. **Review contact.** Version page › App Review Information: your name, phone and email. Sign-in required: off.
5. **Attach the purchases.** Version page › In-App Purchases and Subscriptions › select **Folio Pro (Yearly)** and **Folio Pro (Lifetime)**. A first subscription and a first in-app purchase are only reviewed together with an app version: if this section is skipped, the version can go live while both products stay unapproved, and nobody can buy Pro.
6. **Pick the build** on the version page (the newest TestFlight build of the version you're submitting), check that both products are still listed under In-App Purchases and Subscriptions, then **Add for Review** › **Submit to App Review**.
7. **After approval**, buy the yearly plan on a real iPhone with a Sandbox account and restore it on a second device. Local StoreKit tests don't prove that the App Store will sell the products.

Review usually takes one to two days. The version is set to release automatically once approved.

## Updating the listing later

Edit the text in `Folio/fastlane/metadata/en-US/`, or the captions in `Folio/fastlane/frame_screenshots.py`, then run the App Store workflow again. Bump `MARKETING_VERSION` in the Xcode project for a new store version.
