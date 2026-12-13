#!/usr/bin/env python3
"""Report what's left before Folio can be submitted to App Review.

Read-only, except that PICK_BUILD=1 attaches the newest processed build to
the version when none is attached yet. Prints DONE / TODO per item and never prints personal values
(the review contact's name, phone or email), because CI logs are public.

App Privacy answers and the Paid Apps agreement have no public API, so they
are reported as "check by hand" unless something else proves them.

Environment: ASC_KEY_ID, ASC_ISSUER_ID, ASC_KEY_PATH. Needs PyJWT and cryptography.
"""
import os
import sys

sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))
from asc_products import APIError, BUNDLE_ID, LIFETIME_ID, YEARLY_ID, call  # noqa: E402

VERSION = os.environ.get("FOLIO_VERSION", "1.0.0")
rows = []


def report(state, item, detail=""):
    rows.append((state, item, detail))
    print(f"{state:<6} {item}" + (f": {detail}" if detail else ""), flush=True)


def safe(label, fn):
    try:
        fn()
    except APIError as error:
        report("ERROR", label, str(error)[:300])


def main():
    apps = call("GET", "/v1/apps", params={"filter[bundleId]": BUNDLE_ID})["data"]
    if not apps:
        report("ERROR", "App", f"no app with bundle id {BUNDLE_ID}")
        return 1
    app = apps[0]
    app_id = app["id"]
    print(f"App {app['attributes'].get('name')} ({app_id})\n")

    versions = call("GET", f"/v1/apps/{app_id}/appStoreVersions", params={"filter[platform]": "IOS", "limit": 20})["data"]
    version = next((v for v in versions if v["attributes"].get("versionString") == VERSION), None)
    if not version:
        report("TODO", f"Version {VERSION}", "not created in App Store Connect")
        return 1
    attrs = version["attributes"]
    state = attrs.get("appVersionState") or attrs.get("appStoreState")
    report("INFO", f"Version {VERSION} state", str(state))

    # Price and content rights: both block "Add for Review" when missing.
    def price():
        prices = call("GET", f"/v1/apps/{app_id}/appPriceSchedule/manualPrices", params={"limit": 1})
        report("DONE" if prices.get("data") else "TODO", "App price", "set" if prices.get("data") else "no price chosen (Pricing and Availability)")
    safe("App price", price)
    rights = call("GET", f"/v1/apps/{app_id}").get("data", {}).get("attributes", {}).get("contentRightsDeclaration")
    report("DONE" if rights else "TODO", "Content rights", str(rights) if rights else "not set (App Information)")

    # Builds
    def builds():
        latest = call("GET", "/v1/builds", params={
            "filter[app]": app_id, "sort": "-uploadedDate", "limit": 3,
            "fields[builds]": "version,processingState,uploadedDate,usesNonExemptEncryption,expired",
        })["data"]
        if latest:
            b = latest[0]["attributes"]
            report("INFO", "Newest build", f"{b.get('version')} uploaded {b.get('uploadedDate', '')[:16]}, {b.get('processingState')}")
        chosen = call("GET", f"/v1/appStoreVersions/{version['id']}/build").get("data")
        if not chosen and latest and os.environ.get("PICK_BUILD") == "1" \
                and latest[0]["attributes"].get("processingState") == "VALID":
            call("PATCH", f"/v1/appStoreVersions/{version['id']}/relationships/build",
                 {"data": {"type": "builds", "id": latest[0]["id"]}})
            print("       picked the newest build for this version")
            chosen = call("GET", f"/v1/appStoreVersions/{version['id']}/build").get("data")
        if chosen:
            number = chosen["attributes"].get("version")
            newest = latest[0]["attributes"].get("version") if latest else None
            report("DONE" if number == newest else "TODO", "Build picked for 1.0.0",
                   f"build {number}" + ("" if number == newest else f" (newest is {newest})"))
        else:
            report("TODO", "Build picked for 1.0.0", "none selected")
    safe("Builds", builds)

    # Review contact
    def review():
        detail = call("GET", f"/v1/appStoreVersions/{version['id']}/appStoreReviewDetail").get("data")
        if not detail:
            report("TODO", "App Review contact", "not filled in")
            return
        a = detail["attributes"]
        missing = [label for key, label in [
            ("contactFirstName", "first name"), ("contactLastName", "last name"),
            ("contactPhone", "phone"), ("contactEmail", "email"),
        ] if not (a.get(key) or "").strip()]
        report("TODO" if missing else "DONE", "App Review contact",
               ("missing " + ", ".join(missing)) if missing else "name, phone and email set")
        if a.get("demoAccountRequired"):
            report("TODO", "Sign-in required", "is on; turn it off (Folio has no accounts)")
        notes = (a.get("notes") or "").strip()
        report("DONE" if notes else "INFO", "Review notes", "set" if notes else "empty")
    safe("Review contact", review)

    # Age rating
    def age():
        infos = call("GET", f"/v1/apps/{app_id}/appInfos")["data"]
        editable = next((i for i in infos if i["attributes"].get("appStoreState") not in ("READY_FOR_SALE", "REPLACED_WITH_NEW_INFO")), infos[0] if infos else None)
        if not editable:
            report("ERROR", "Age rating", "no app info record")
            return
        rating = editable["attributes"].get("appStoreAgeRating")
        decl = call("GET", f"/v1/appInfos/{editable['id']}/ageRatingDeclaration").get("data")
        if not decl:
            report("TODO", "Age rating", "questionnaire not started")
            return
        values = decl["attributes"]
        # Optional fields: a link, Korea's GRAC number, and the kids band
        # (only for apps in the Kids category). Empty is the right answer.
        optional = {"developerAgeRatingInfoUrl", "gracRatingClassificationNumber", "kidsAgeBand"}
        unanswered = [k for k, v in values.items() if v is None and k not in optional]
        if unanswered:
            report("TODO", "Age rating", f"{len(unanswered)} of {len(values)} unanswered: {', '.join(sorted(unanswered))}")
        else:
            report("DONE", "Age rating", f"all answered{f', rating {rating}' if rating else ''}")
    safe("Age rating", age)

    # In-app purchases
    def purchases():
        iaps = call("GET", f"/v1/apps/{app_id}/inAppPurchasesV2", params={"limit": 50})["data"]
        for iap in iaps:
            a = iap["attributes"]
            if a.get("productId") == LIFETIME_ID:
                report("INFO", "Folio Pro (Lifetime)", str(a.get("state")))
        groups = call("GET", f"/v1/apps/{app_id}/subscriptionGroups")["data"]
        for group in groups:
            for sub in call("GET", f"/v1/subscriptionGroups/{group['id']}/subscriptions")["data"]:
                a = sub["attributes"]
                if a.get("productId") == YEARLY_ID:
                    report("INFO", "Folio Pro (Yearly)", str(a.get("state")))
    safe("In-app purchases", purchases)

    # Submissions
    def submissions():
        subs = call("GET", "/v1/reviewSubmissions", params={"filter[app]": app_id, "limit": 5})["data"]
        if not subs:
            report("TODO", "Submitted for review", "nothing submitted yet")
        for s in subs:
            a = s["attributes"]
            report("INFO", "Review submission", f"{a.get('state')} (created {str(a.get('submittedDate') or '')[:16] or 'not sent'})")
    safe("Submissions", submissions)

    report("CHECK", "Paid Apps agreement", "no API; check Business > Agreements says Active")
    report("CHECK", "App Privacy", "no API; check it says Published under App Privacy")

    todo = [r for r in rows if r[0] in ("TODO", "ERROR")]
    print(f"\n{len(todo)} item(s) left that the API can see.")
    summary = os.environ.get("GITHUB_STEP_SUMMARY")
    if summary:
        with open(summary, "a") as handle:
            handle.write("| State | Item | Detail |\n|---|---|---|\n")
            for state, item, detail in rows:
                handle.write(f"| {state} | {item} | {detail} |\n")
    return 0


if __name__ == "__main__":
    sys.exit(main())
