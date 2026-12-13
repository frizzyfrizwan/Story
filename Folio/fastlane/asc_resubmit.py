#!/usr/bin/env python3
"""Make sure Folio's first review submission includes both Pro products.

The first subscription can only be approved together with an app version.
If Folio Pro (Yearly) is not already waiting for review, this:

  1. cancels the open review submission (if one is waiting),
  2. attaches Folio Pro (Yearly) and Folio Pro (Lifetime) for review,
  3. creates a submission with the app version and submits it.

Safe to run again: it does nothing once Yearly is waiting for review.
Never prints personal values. Environment: ASC_KEY_ID, ASC_ISSUER_ID,
ASC_KEY_PATH, FOLIO_VERSION.
"""
import os
import sys
import time

sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))
from asc_products import APIError, BUNDLE_ID, LIFETIME_ID, YEARLY_ID, call  # noqa: E402

VERSION = os.environ.get("FOLIO_VERSION", "1.0.0")
IN_REVIEW = {"WAITING_FOR_REVIEW", "IN_REVIEW", "APPROVED"}
OPEN = {"READY_FOR_REVIEW", "WAITING_FOR_REVIEW", "IN_REVIEW", "UNRESOLVED_ISSUES"}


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
    return call("GET", "/v1/reviewSubmissions", params={"filter[app]": app_id, "filter[platform]": "IOS", "limit": 10})["data"]


def wait_for(predicate, what, seconds=240):
    deadline = time.time() + seconds
    while time.time() < deadline:
        if predicate():
            return True
        time.sleep(10)
    print(f"!!   timed out waiting for {what}")
    return False


def main():
    app = call("GET", "/v1/apps", params={"filter[bundleId]": BUNDLE_ID})["data"][0]
    app_id = app["id"]
    lifetime, yearly = products(app_id)
    if not yearly or not lifetime:
        print("!!   could not find both Pro products")
        return 1
    print(f"Yearly: {yearly['attributes']['state']}, Lifetime: {lifetime['attributes']['state']}")
    if yearly["attributes"]["state"] in IN_REVIEW:
        print("OK   Yearly is already in review; nothing to do")
        return 0

    # 1. Cancel the open submission so the version can go again with Yearly.
    for sub in submissions(app_id):
        state = sub["attributes"]["state"]
        if state in ("WAITING_FOR_REVIEW", "UNRESOLVED_ISSUES"):
            call("PATCH", f"/v1/reviewSubmissions/{sub['id']}",
                 {"data": {"type": "reviewSubmissions", "id": sub["id"], "attributes": {"canceled": True}}})
            print(f"OK   cancelling submission {sub['id']} ({state})")
    wait_for(lambda: not any(s["attributes"]["state"] in ("WAITING_FOR_REVIEW", "CANCELING")
                             for s in submissions(app_id)), "the cancellation to finish")

    # Content rights must be declared before anything can be added for review.
    attrs = call("GET", f"/v1/apps/{app_id}")["data"]["attributes"]
    if not attrs.get("contentRightsDeclaration"):
        call("PATCH", f"/v1/apps/{app_id}", {"data": {"type": "apps", "id": app_id, "attributes": {
            "contentRightsDeclaration": "DOES_NOT_USE_THIRD_PARTY_CONTENT"}}})
        print("OK   content rights: no third-party content")

    # 2. Attach both products for review with the next version.
    attach_failed = False
    for kind, path, item in (
        ("subscriptionSubmissions", "subscription", yearly),
        ("inAppPurchaseSubmissions", "inAppPurchaseV2", lifetime),
    ):
        try:
            call("POST", f"/v1/{kind}", {"data": {"type": kind, "relationships": {
                path: rel(item["type"], item["id"])}}})
            print(f"OK   {item['attributes']['productId']} added for review")
        except APIError as error:
            print(f"!!   {item['attributes']['productId']} could not be added: {error.body[:1500]}")
            attach_failed = True
    if attach_failed:
        # Never send the app without its purchases: the paywall would offer
        # products that can't be bought. Leave it for the person to finish.
        print("!!   stopped before submitting; nothing is in review now")
        return 1

    # 3. Submit the version (the products ride along with it).
    versions = call("GET", f"/v1/apps/{app_id}/appStoreVersions", params={"filter[platform]": "IOS"})["data"]
    version = next(v for v in versions if v["attributes"].get("versionString") == VERSION)
    draft = next((s for s in submissions(app_id) if s["attributes"]["state"] == "READY_FOR_REVIEW"), None)
    if not draft:
        draft = call("POST", "/v1/reviewSubmissions", {"data": {
            "type": "reviewSubmissions", "attributes": {"platform": "IOS"},
            "relationships": {"app": rel("apps", app_id)}}})["data"]
        print(f"OK   new submission {draft['id']}")
    items = call("GET", f"/v1/reviewSubmissions/{draft['id']}/items", params={"include": "appStoreVersion"})["data"]
    has_version = any((i.get("relationships", {}).get("appStoreVersion", {}).get("data") or {}).get("id") == version["id"]
                      for i in items)
    if not has_version:
        call("POST", "/v1/reviewSubmissionItems", {"data": {"type": "reviewSubmissionItems", "relationships": {
            "reviewSubmission": rel("reviewSubmissions", draft["id"]),
            "appStoreVersion": rel("appStoreVersions", version["id"])}}})
        print(f"OK   version {VERSION} added to the submission")
    call("PATCH", f"/v1/reviewSubmissions/{draft['id']}",
         {"data": {"type": "reviewSubmissions", "id": draft["id"], "attributes": {"submitted": True}}})
    print(f"OK   submitted {draft['id']}")

    time.sleep(20)
    lifetime, yearly = products(app_id)
    final = call("GET", f"/v1/reviewSubmissions/{draft['id']}")["data"]["attributes"]["state"]
    print(f"\nSubmission: {final}\nYearly: {yearly['attributes']['state']}\nLifetime: {lifetime['attributes']['state']}")
    return 0


if __name__ == "__main__":
    try:
        sys.exit(main())
    except APIError as error:
        print(f"!!   {error}")
        sys.exit(1)
