"""Check the database server that Network uses in the VM."""

import sys

from pymongo import MongoClient

with MongoClient("mongodb://127.0.0.1:27117", serverSelectionTimeoutMS=15000) as client:
    if client.ace.site.find_one({"name": "default"}) is None:
        sys.exit("The Network application has no default site")

    # Network reinitialises its own collections until setup finishes.
    records = client.integration.sites
    fixture = {"_id": "fixture", "name": "testsite", "vlan": 42}
    if sys.argv[1] == "populate":
        records.insert_one(fixture)
    elif sys.argv[1] == "verify":
        actual = list(records.find())
        if actual != [fixture]:
            sys.exit(f"Expected Network database fixture {fixture}, found {actual}")
    else:
        sys.exit("Expected populate or verify")
