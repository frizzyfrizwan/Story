#!/usr/bin/env python3
"""Set up Folio's price and in-app purchases in App Store Connect.

Idempotent: each step checks what exists and only creates what is missing.

  * App price: Free.
  * Folio Pro (Yearly): auto-renewable subscription, $19.99/year with a
    one-week free trial, available everywhere.
  * Folio Pro (Lifetime): non-consumable, $29.99, available everywhere.
  * A review screenshot of the paywall for both.

Environment: ASC_KEY_ID, ASC_ISSUER_ID, ASC_KEY_PATH (the .p8 file),
REVIEW_SCREENSHOT (a PNG of the paywall). Needs PyJWT and cryptography.
"""
import hashlib
import json
import os
import sys
import time
import urllib.error
import urllib.parse
import urllib.request

import jwt

BASE = "https://api.appstoreconnect.apple.com"
BUNDLE_ID = "com.faisalrizwan.folio"
YEARLY_ID = "com.faisalrizwan.folio.pro.yearly"
LIFETIME_ID = "com.faisalrizwan.folio.pro.lifetime"
YEARLY_PRICE = "19.99"
LIFETIME_PRICE = "29.99"
REVIEW_NOTE = (
    "Folio Pro unlocks Fill it for me, Ask Folio, Smart Redact, searchable scans and unlimited "
    "signatures. Open the paywall from Settings > See what's in Pro, or tap any feature marked Pro. "
    "Restore purchases is in Settings."
)

failures = []


def manual_prices(app_id):
    """The app's chosen prices; empty until a price is picked."""
    schedule = call("GET", f"/v1/apps/{app_id}/appPriceSchedule").get("data")
    if not schedule:
        return {"data": []}
    return call("GET", f"/v1/appPriceSchedules/{schedule['id']}/manualPrices", params={"limit": 1})


class APIError(Exception):
    def __init__(self, status, body):
        super().__init__(f"HTTP {status}: {body[:800]}")
        self.status = status
        self.body = body


def token():
    key = open(os.environ["ASC_KEY_PATH"]).read()
    now = int(time.time())
    return jwt.encode(
        {"iss": os.environ["ASC_ISSUER_ID"], "iat": now, "exp": now + 1100, "aud": "appstoreconnect-v1"},
        key,
        algorithm="ES256",
        headers={"kid": os.environ["ASC_KEY_ID"], "typ": "JWT"},
    )


def call(method, path, body=None, params=None):
    url = path if path.startswith("http") else BASE + path
    if params:
        url += ("&" if "?" in url else "?") + urllib.parse.urlencode(params)
    data = json.dumps(body).encode() if body is not None else None
    request = urllib.request.Request(url, data=data, method=method)
    request.add_header("Authorization", f"Bearer {token()}")
    if data is not None:
        request.add_header("Content-Type", "application/json")
    for attempt in range(4):
        try:
            with urllib.request.urlopen(request, timeout=60) as response:
                raw = response.read()
                return json.loads(raw) if raw else {}
        except urllib.error.HTTPError as error:
            text = error.read().decode(errors="replace")
            if error.code == 429 or error.code >= 500:
                time.sleep(2 ** attempt * 3)
                continue
            raise APIError(error.code, text)
    raise APIError(599, "gave up after retries")


def get_all(path, params=None):
    items, url, query = [], path, dict(params or {})
    query.setdefault("limit", 200)
    while url:
        page = call("GET", url, params=query)
        items += page.get("data", [])
        url = page.get("links", {}).get("next")
        query = None
    return items


def step(name, function):
    try:
        result = function()
        print(f"OK   {name}" + (f": {result}" if isinstance(result, str) else ""))
        return result
    except APIError as error:
        print(f"FAIL {name}: {error}")
        failures.append(name)
    except Exception as error:  # keep going; report at the end
        print(f"FAIL {name}: {error!r}")
        failures.append(name)
    return None


def relationship(kind, identifier):
    return {"data": {"type": kind, "id": identifier}}


def territories():
    return [item["id"] for item in get_all("/v1/territories")]


def find_price_point(path, price, territory="USA"):
    for point in get_all(path, {"filter[territory]": territory}):
        try:
            if abs(float(point["attributes"].get("customerPrice")) - float(price)) < 0.001:
                return point["id"]
        except (TypeError, ValueError):
            continue
    raise RuntimeError(f"no {price} price point in {territory}")


def upload_screenshot(create_path, kind, relation_name, relation_type, owner_id, file_path):
    data = open(file_path, "rb").read()
    created = call("POST", create_path, {
        "data": {
            "type": kind,
            "attributes": {"fileName": os.path.basename(file_path), "fileSize": len(data)},
            "relationships": {relation_name: relationship(relation_type, owner_id)},
        }
    })["data"]
    for operation in created["attributes"]["uploadOperations"]:
        chunk = data[operation["offset"]: operation["offset"] + operation["length"]]
        request = urllib.request.Request(operation["url"], data=chunk, method=operation["method"])
        for header in operation.get("requestHeaders", []):
            request.add_header(header["name"], header["value"])
        urllib.request.urlopen(request, timeout=120).read()
    call("PATCH", f"{create_path}/{created['id']}", {
        "data": {
            "type": kind,
            "id": created["id"],
            "attributes": {"uploaded": True, "sourceFileChecksum": hashlib.md5(data).hexdigest()},
        }
    })
    return created["id"]


def main():
    screenshot = os.environ.get("REVIEW_SCREENSHOT", "")
    apps = get_all("/v1/apps", {"filter[bundleId]": BUNDLE_ID})
    if not apps:
        print(f"No app record for {BUNDLE_ID} in App Store Connect.")
        return 1
    app_id = apps[0]["id"]
    print(f"App {apps[0]['attributes'].get('name')} ({app_id})")
    all_territories = step("territories", territories) or ["USA"]

    # ---- App price: Free ---------------------------------------------------
    def app_price():
        try:
            # Every app has a schedule object, even with no price in it; only
            # a manual price means a price was actually chosen.
            prices = manual_prices(app_id)
            if prices.get("data"):
                return "already set"
        except APIError as error:
            if error.status != 404:
                raise
        point = find_price_point(f"/v1/apps/{app_id}/appPricePoints", "0.0")
        call("POST", "/v1/appPriceSchedules", {
            "data": {
                "type": "appPriceSchedules",
                "relationships": {
                    "app": relationship("apps", app_id),
                    "baseTerritory": relationship("territories", "USA"),
                    "manualPrices": {"data": [{"type": "appPrices", "id": "${free}"}]},
                },
            },
            "included": [{
                "type": "appPrices",
                "id": "${free}",
                "attributes": {"startDate": None},
                "relationships": {"appPricePoint": relationship("appPricePoints", point)},
            }],
        })
        return "Free"
    step("app price", app_price)

    # ---- Content rights: Folio shows only the user's own documents ----------
    def content_rights():
        app = call("GET", f"/v1/apps/{app_id}")["data"]
        if app["attributes"].get("contentRightsDeclaration"):
            return "already set"
        call("PATCH", f"/v1/apps/{app_id}", {"data": {
            "type": "apps", "id": app_id,
            "attributes": {"contentRightsDeclaration": "DOES_NOT_USE_THIRD_PARTY_CONTENT"},
        }})
        return "no third-party content"

    step("content rights", content_rights)

    # ---- Lifetime: non-consumable ------------------------------------------
    def lifetime():
        found = get_all(f"/v1/apps/{app_id}/inAppPurchasesV2", {"filter[productId]": LIFETIME_ID})
        if found:
            return found[0]["id"]
        return call("POST", "/v2/inAppPurchases", {
            "data": {
                "type": "inAppPurchases",
                "attributes": {
                    "name": "Folio Pro Lifetime",
                    "productId": LIFETIME_ID,
                    "inAppPurchaseType": "NON_CONSUMABLE",
                    "reviewNote": REVIEW_NOTE,
                    "familySharable": True,
                },
                "relationships": {"app": relationship("apps", app_id)},
            }
        })["data"]["id"]
    lifetime_id = step("lifetime product", lifetime)

    if lifetime_id:
        def lifetime_localization():
            if get_all(f"/v2/inAppPurchases/{lifetime_id}/inAppPurchaseLocalizations"):
                return "already set"
            call("POST", "/v1/inAppPurchaseLocalizations", {
                "data": {
                    "type": "inAppPurchaseLocalizations",
                    "attributes": {"locale": "en-US", "name": "Folio Pro (Lifetime)", "description": "Every Pro feature, forever."},
                    "relationships": {"inAppPurchaseV2": relationship("inAppPurchases", lifetime_id)},
                }
            })
            return "en-US"
        step("lifetime localization", lifetime_localization)

        def lifetime_price():
            try:
                if call("GET", f"/v2/inAppPurchases/{lifetime_id}/iapPriceSchedule").get("data"):
                    return "already set"
            except APIError as error:
                if error.status != 404:
                    raise
            point = find_price_point(f"/v2/inAppPurchases/{lifetime_id}/pricePoints", LIFETIME_PRICE)
            call("POST", "/v1/inAppPurchasePriceSchedules", {
                "data": {
                    "type": "inAppPurchasePriceSchedules",
                    "relationships": {
                        "inAppPurchase": relationship("inAppPurchases", lifetime_id),
                        "baseTerritory": relationship("territories", "USA"),
                        "manualPrices": {"data": [{"type": "inAppPurchasePrices", "id": "${base}"}]},
                    },
                },
                "included": [{
                    "type": "inAppPurchasePrices",
                    "id": "${base}",
                    "attributes": {"startDate": None},
                    "relationships": {
                        "inAppPurchasePricePoint": relationship("inAppPurchasePricePoints", point),
                        "inAppPurchaseV2": relationship("inAppPurchases", lifetime_id),
                    },
                }],
            })
            return f"${LIFETIME_PRICE}"
        step("lifetime price", lifetime_price)

        def lifetime_availability():
            try:
                if call("GET", f"/v2/inAppPurchases/{lifetime_id}/inAppPurchaseAvailability").get("data"):
                    return "already set"
            except APIError as error:
                if error.status != 404:
                    raise
            call("POST", "/v1/inAppPurchaseAvailabilities", {
                "data": {
                    "type": "inAppPurchaseAvailabilities",
                    "attributes": {"availableInNewTerritories": True},
                    "relationships": {
                        "inAppPurchase": relationship("inAppPurchases", lifetime_id),
                        "availableTerritories": {"data": [{"type": "territories", "id": t} for t in all_territories]},
                    },
                }
            })
            return f"{len(all_territories)} territories"
        step("lifetime availability", lifetime_availability)

        if screenshot:
            def lifetime_screenshot():
                try:
                    if call("GET", f"/v2/inAppPurchases/{lifetime_id}/appStoreReviewScreenshot").get("data"):
                        return "already set"
                except APIError as error:
                    if error.status != 404:
                        raise
                return upload_screenshot(
                    "/v1/inAppPurchaseAppStoreReviewScreenshots", "inAppPurchaseAppStoreReviewScreenshots",
                    "inAppPurchaseV2", "inAppPurchases", lifetime_id, screenshot,
                )
            step("lifetime review screenshot", lifetime_screenshot)

    # ---- Yearly: auto-renewable subscription -------------------------------
    def group():
        found = [g for g in get_all(f"/v1/apps/{app_id}/subscriptionGroups") if g["attributes"].get("referenceName") == "Folio Pro"]
        if found:
            return found[0]["id"]
        return call("POST", "/v1/subscriptionGroups", {
            "data": {
                "type": "subscriptionGroups",
                "attributes": {"referenceName": "Folio Pro"},
                "relationships": {"app": relationship("apps", app_id)},
            }
        })["data"]["id"]
    group_id = step("subscription group", group)

    if group_id:
        def group_localization():
            if get_all(f"/v1/subscriptionGroups/{group_id}/subscriptionGroupLocalizations"):
                return "already set"
            call("POST", "/v1/subscriptionGroupLocalizations", {
                "data": {
                    "type": "subscriptionGroupLocalizations",
                    "attributes": {"locale": "en-US", "name": "Folio Pro"},
                    "relationships": {"subscriptionGroup": relationship("subscriptionGroups", group_id)},
                }
            })
            return "en-US"
        step("group localization", group_localization)

        def yearly():
            found = [s for s in get_all(f"/v1/subscriptionGroups/{group_id}/subscriptions") if s["attributes"].get("productId") == YEARLY_ID]
            if found:
                return found[0]["id"]
            return call("POST", "/v1/subscriptions", {
                "data": {
                    "type": "subscriptions",
                    "attributes": {
                        "name": "Folio Pro Yearly",
                        "productId": YEARLY_ID,
                        "subscriptionPeriod": "ONE_YEAR",
                        "familySharable": True,
                        "reviewNote": REVIEW_NOTE,
                        "groupLevel": 1,
                    },
                    "relationships": {"group": relationship("subscriptionGroups", group_id)},
                }
            })["data"]["id"]
        yearly_id = step("yearly subscription", yearly)

        if yearly_id:
            def yearly_localization():
                if get_all(f"/v1/subscriptions/{yearly_id}/subscriptionLocalizations"):
                    return "already set"
                call("POST", "/v1/subscriptionLocalizations", {
                    "data": {
                        "type": "subscriptionLocalizations",
                        "attributes": {"locale": "en-US", "name": "Folio Pro (Yearly)", "description": "Fill it for me, Ask Folio and Smart Redact"},
                        "relationships": {"subscription": relationship("subscriptions", yearly_id)},
                    }
                })
                return "en-US"
            step("yearly localization", yearly_localization)

            def yearly_availability():
                try:
                    if call("GET", f"/v1/subscriptions/{yearly_id}/subscriptionAvailability").get("data"):
                        return "already set"
                except APIError as error:
                    if error.status != 404:
                        raise
                call("POST", "/v1/subscriptionAvailabilities", {
                    "data": {
                        "type": "subscriptionAvailabilities",
                        "attributes": {"availableInNewTerritories": True},
                        "relationships": {
                            "subscription": relationship("subscriptions", yearly_id),
                            "availableTerritories": {"data": [{"type": "territories", "id": t} for t in all_territories]},
                        },
                    }
                })
                return f"{len(all_territories)} territories"
            step("yearly availability", yearly_availability)

            def yearly_prices():
                if get_all(f"/v1/subscriptions/{yearly_id}/prices", {"limit": 1}):
                    return "already set"
                base = find_price_point(f"/v1/subscriptions/{yearly_id}/pricePoints", YEARLY_PRICE)
                points = [(base, "USA")]
                for item in get_all(f"/v1/subscriptionPricePoints/{base}/equalizations", {"include": "territory"}):
                    territory = item.get("relationships", {}).get("territory", {}).get("data", {}).get("id")
                    if territory and territory != "USA" and territory in all_territories:
                        points.append((item["id"], territory))
                set_count = 0
                for point, territory in points:
                    try:
                        call("POST", "/v1/subscriptionPrices", {
                            "data": {
                                "type": "subscriptionPrices",
                                "attributes": {"startDate": None, "preserveCurrentPrice": False},
                                "relationships": {
                                    "subscription": relationship("subscriptions", yearly_id),
                                    "subscriptionPricePoint": relationship("subscriptionPricePoints", point),
                                    "territory": relationship("territories", territory),
                                },
                            }
                        })
                        set_count += 1
                    except APIError as error:
                        print(f"     price {territory}: {error}")
                return f"{set_count} of {len(points)} territories"
            step("yearly prices", yearly_prices)

            def yearly_trial():
                if get_all(f"/v1/subscriptions/{yearly_id}/introductoryOffers", {"limit": 1}):
                    return "already set"
                created = 0
                for territory in all_territories:
                    try:
                        call("POST", "/v1/subscriptionIntroductoryOffers", {
                            "data": {
                                "type": "subscriptionIntroductoryOffers",
                                "attributes": {"duration": "ONE_WEEK", "offerMode": "FREE_TRIAL", "numberOfPeriods": 1},
                                "relationships": {
                                    "subscription": relationship("subscriptions", yearly_id),
                                    "territory": relationship("territories", territory),
                                },
                            }
                        })
                        created += 1
                    except APIError as error:
                        if created == 0 and territory == all_territories[0]:
                            raise
                return f"1-week free trial in {created} territories"
            step("yearly free trial", yearly_trial)

            if screenshot:
                def yearly_screenshot():
                    try:
                        if call("GET", f"/v1/subscriptions/{yearly_id}/appStoreReviewScreenshot").get("data"):
                            return "already set"
                    except APIError as error:
                        if error.status != 404:
                            raise
                    return upload_screenshot(
                        "/v1/subscriptionAppStoreReviewScreenshots", "subscriptionAppStoreReviewScreenshots",
                        "subscription", "subscriptions", yearly_id, screenshot,
                    )
                step("yearly review screenshot", yearly_screenshot)

    if failures:
        print(f"\n{len(failures)} step(s) failed: {', '.join(failures)}")
        return 1
    print("\nPrice and in-app purchases are set up.")
    return 0


if __name__ == "__main__":
    sys.exit(main())
