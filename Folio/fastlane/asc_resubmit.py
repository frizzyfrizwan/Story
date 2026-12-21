#!/usr/bin/env python3
"""Send Folio for review with both Pro products.

The first subscription and the first one-time purchase can only be
approved together with an app version. This:

  1. prints where the versions, builds, submissions and products stand,
  2. stops there when DRY_RUN=1,
  3. cancels a submission that is waiting without Folio Pro (Yearly),
  4. moves the editable version to the newest tested build (FOLIO_VERSION),
  5. puts that version in a review submission, then attaches both products,
  6. submits only if both products were attached; otherwise it takes the
     version back out so nothing goes to review without its purchases.

Safe to run again: it does nothing once Yearly is waiting for review.
Never prints personal values. Environment: ASC_KEY_ID, ASC_ISSUER_ID,
ASC_KEY_PATH, FOLIO_VERSION, DRY_RUN.
"""
import os
import sys
import time

sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))
from asc_products import APIError, BUNDLE_ID, LIFETIME_ID, YEARLY_ID, call  # noqa: E402

VERSION = os.environ.get("FOLIO_VERSION", "1.0.0")
DRY_RUN = os.environ.get("DRY_RUN") == "1"
IN_REVIEW = {"WAITING_FOR_REVIEW", "IN_REVIEW", "APPROVED"}
EDITABLE = {"PREPARE_FOR_SUBMISSION", "DEVELOPER_REJECTED", "REJECTED",
            "METADATA_REJECTED", "INVALID_BINARY"}


def rel(kind, ident):
    return {"data": {"type": kind, "id": ident}}


def products(app_id):
    lifetime = next(
        (i for i in call("GET", f"/v1/apps/{app_id}/inAppPurchasesV2", params={"limit": 50})["data"]
         if i["attributes"].get("productId") == LIFETIME_ID), None)
    yearly = None
    for group in call("GET", f"/v1/apps/{app_id}/subscriptionGroups")["data"]:
        for sub in call("GET", f"/v1/subscriptionGroups/{group['id']}/subscriptions")["data"]:
            if sub["attributes"].get("productId") == YEARLY_ID:
                yearly = sub
    return lifetime, yearly


def submissions(app_id):
    return call("GET", "/v1/reviewSubmissions",
                params={"filter[app]": app_id, "filter[platform]": "IOS", "limit": 10})["data"]


def versions(app_id):
    return call("GET", f"/v1/apps/{app_id}/appStoreVersions",
                params={"filter[platform]": "IOS", "limit": 10})["data"]


def version_state(version):
    attrs = version["attributes"]
    return attrs.get("appVersionState") or attrs.get("appStoreState")


def attached_build(version_id):
    data = call("GET", f"/v1/appStoreVersions/{version_id}/build")["data"]
    return data


def newest_build(app_id, version_string):
    data = call("GET", "/v1/builds", params={
        "filter[app]": app_id, "filter[preReleaseVersion.version]": version_string,
        "filter[processingState]": "VALID", "sort": "-uploadedDate", "limit": 1})["data"]
    return data[0] if data else None


NOTES = os.path.join(os.path.dirname(os.path.abspath(__file__)), "metadata", "en-US", "release_notes.txt")


def new_version(app_id, tested):
    if not tested:
        print(f"!!   no tested build for {VERSION}; nothing changed")
        return None
    if any(v["attributes"]["versionString"] == VERSION for v in versions(app_id)):
        print(f"!!   version {VERSION} exists but can't be edited; nothing changed")
        return None
    previous = versions(app_id)[0]
    version = call("POST", "/v1/appStoreVersions", {"data": {
        "type": "appStoreVersions",
        "attributes": {"platform": "IOS", "versionString": VERSION, "releaseType": "AFTER_APPROVAL"},
        "relationships": {"app": rel("apps", app_id), "build": rel("builds", tested["id"])}}})["data"]
    print(f"OK   version {VERSION} created with build {tested['attributes']['version']}")

    notes = open(NOTES).read().strip()
    for loc in call("GET", f"/v1/appStoreVersions/{version['id']}/appStoreVersionLocalizations")["data"]:
        call("PATCH", f"/v1/appStoreVersionLocalizations/{loc['id']}", {"data": {
            "type": "appStoreVersionLocalizations", "id": loc["id"], "attributes": {"whatsNew": notes}}})
        print(f"OK   what's new set for {loc['attributes']['locale']}")

    # Review contact and notes: copy from the live version if they didn't
    # come across. Values are never printed.
    try:
        has_detail = call("GET", f"/v1/appStoreVersions/{version['id']}/appStoreReviewDetail")["data"]
    except APIError:
        has_detail = None
    if not has_detail:
        try:
            old = call("GET", f"/v1/appStoreVersions/{previous['id']}/appStoreReviewDetail")["data"]
        except APIError:
            old = None
        if old:
            keep = ("contactFirstName", "contactLastName", "contactPhone", "contactEmail",
                    "demoAccountRequired", "notes")
            call("POST", "/v1/appStoreReviewDetails", {"data": {
                "type": "appStoreReviewDetails",
                "attributes": {k: old["attributes"][k] for k in keep if old["attributes"].get(k) is not None},
                "relationships": {"appStoreVersion": rel("appStoreVersions", version["id"])}}})
            print("OK   review contact copied from the live version")
    return version


def wait_for(predicate, what, seconds=240):
    deadline = time.time() + seconds
    while time.time() < deadline:
        if predicate():
            return True
        time.sleep(10)
    print(f"!!   timed out waiting for {what}")
    return False


def report(app_id):
    for v in versions(app_id):
        build = attached_build(v["id"])
        number = build["attributes"]["version"] if build else "none"
        print(f"INFO version {v['attributes']['versionString']}: {version_state(v)}, build {number}")
    for s in submissions(app_id):
        print(f"INFO submission {s['id']}: {s['attributes']['state']}")
    lifetime, yearly = products(app_id)
    print(f"INFO Yearly: {yearly['attributes']['state'] if yearly else 'missing'}, "
          f"Lifetime: {lifetime['attributes']['state'] if lifetime else 'missing'}")
    tested = newest_build(app_id, VERSION)
    print(f"INFO newest tested build for {VERSION}: {tested['attributes']['version'] if tested else 'none'}")
    return lifetime, yearly, tested


def main():
    app = call("GET", "/v1/apps", params={"filter[bundleId]": BUNDLE_ID})["data"][0]
    app_id = app["id"]
    lifetime, yearly, tested = report(app_id)
    if not yearly or not lifetime:
        print("!!   could not find both Pro products")
        return 1
    if yearly["attributes"]["state"] in IN_REVIEW:
        print("OK   Yearly is already in review; nothing to do")
        return 0
    if DRY_RUN:
        print("--   dry run: nothing changed")
        return 0

    # 1. Cancel a submission that is waiting without Yearly.
    for sub in submissions(app_id):
        state = sub["attributes"]["state"]
        if state in ("WAITING_FOR_REVIEW", "UNRESOLVED_ISSUES"):
            call("PATCH", f"/v1/reviewSubmissions/{sub['id']}",
                 {"data": {"type": "reviewSubmissions", "id": sub["id"], "attributes": {"canceled": True}}})
            print(f"OK   cancelling submission {sub['id']} ({state})")
    wait_for(lambda: not any(s["attributes"]["state"] in ("WAITING_FOR_REVIEW", "CANCELING")
                             for s in submissions(app_id)), "the cancellation to finish")

    # 2. The editable version, on the newest tested build. Once a version is
    #    live, the next one is created for the tested build.
    version = next((v for v in versions(app_id) if version_state(v) in EDITABLE), None)
    if not version:
        version = new_version(app_id, tested)
        if not version:
            return 1
    if tested and version["attributes"]["versionString"] != VERSION:
        call("PATCH", f"/v1/appStoreVersions/{version['id']}", {"data": {
            "type": "appStoreVersions", "id": version["id"], "attributes": {"versionString": VERSION}}})
        print(f"OK   version {version['attributes']['versionString']} renamed to {VERSION}")
    current = attached_build(version["id"])
    if tested and (not current or current["id"] != tested["id"]):
        call("PATCH", f"/v1/appStoreVersions/{version['id']}/relationships/build",
             {"data": {"type": "builds", "id": tested["id"]}})
        print(f"OK   build {tested['attributes']['version']} attached")
    elif not current:
        print("!!   no tested build to attach; nothing submitted")
        return 1

    attrs = call("GET", f"/v1/apps/{app_id}")["data"]["attributes"]
    if not attrs.get("contentRightsDeclaration"):
        call("PATCH", f"/v1/apps/{app_id}", {"data": {"type": "apps", "id": app_id, "attributes": {
            "contentRightsDeclaration": "DOES_NOT_USE_THIRD_PARTY_CONTENT"}}})
        print("OK   content rights: no third-party content")

    # 3. Put the version in a draft submission first, so the products have a
    #    version to go with.
    draft = next((s for s in submissions(app_id) if s["attributes"]["state"] == "READY_FOR_REVIEW"), None)
    if not draft:
        draft = call("POST", "/v1/reviewSubmissions", {"data": {
            "type": "reviewSubmissions", "attributes": {"platform": "IOS"},
            "relationships": {"app": rel("apps", app_id)}}})["data"]
        print(f"OK   new submission {draft['id']}")
    items = call("GET", f"/v1/reviewSubmissions/{draft['id']}/items", params={"include": "appStoreVersion"})["data"]
    item = next((i for i in items
                 if (i.get("relationships", {}).get("appStoreVersion", {}).get("data") or {}).get("id") == version["id"]),
                None)
    if not item:
        item = call("POST", "/v1/reviewSubmissionItems", {"data": {"type": "reviewSubmissionItems", "relationships": {
            "reviewSubmission": rel("reviewSubmissions", draft["id"]),
            "appStoreVersion": rel("appStoreVersions", version["id"])}}})["data"]
        print(f"OK   version {VERSION} added to the submission")

    # 4. Attach both products.
    attach_failed = False
    for kind, path, product in (
        ("subscriptionSubmissions", "subscription", yearly),
        ("inAppPurchaseSubmissions", "inAppPurchaseV2", lifetime),
    ):
        try:
            call("POST", f"/v1/{kind}", {"data": {"type": kind, "relationships": {
                path: rel(product["type"], product["id"])}}})
            print(f"OK   {product['attributes']['productId']} added for review")
        except APIError as error:
            print(f"!!   {product['attributes']['productId']} could not be added: {error.body[:1500]}")
            attach_failed = True
    if attach_failed:
        # Never send the app without its purchases. Take the version back out
        # so the person can pick the products on the version page.
        try:
            call("DELETE", f"/v1/reviewSubmissionItems/{item['id']}")
            print("OK   version taken back out of the draft submission")
        except APIError as error:
            print(f"--   could not take the version out: {error.body[:300]}")
        print("!!   stopped before submitting; nothing is in review now")
        return 1

    call("PATCH", f"/v1/reviewSubmissions/{draft['id']}",
         {"data": {"type": "reviewSubmissions", "id": draft["id"], "attributes": {"submitted": True}}})
    print(f"OK   submitted {draft['id']}")
    time.sleep(20)
    report(app_id)
    return 0


if __name__ == "__main__":
    try:
        sys.exit(main())
    except APIError as error:
        print(f"!!   {error}")
        sys.exit(1)
