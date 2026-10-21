"""One-off: shrink the item images already in the consolidator's `master-file`
bucket (items/ prefix).

The POS uploaded picker output as-is (up to 1920px, often lossless PNG, ~2MB
each). This re-encodes every large image to a <=1024px JPEG (q80, ~100KB),
uploads it as items/<name>.jpg with a 1-day cache, repoints item.image_object,
then deletes the old object. Order per file: backup -> upload -> repoint ->
delete, so no row ever points at a missing object.

Usage (Python 3 + Pillow):
    set CONSOLIDATOR_URL=http://192.168.1.228:8000      (default)
    set CONSOLIDATOR_SERVICE_KEY=<service_role key>     (never commit it)
    python shrink_item_images.py              # dry run: report only, no writes
    python shrink_item_images.py --apply      # backup + rewrite
    python shrink_item_images.py --apply --delete-orphans

Backups go to ./item_images_backup_<timestamp>/ (originals, untouched) before
anything is written. Afterwards run "Download Master File to Local" on each POS.
"""

import argparse
import io
import json
import os
import sys
import time
import urllib.error
import urllib.parse
import urllib.request

from PIL import Image, ImageOps

BUCKET = "master-file"
PREFIX = "items"
MAX_SIDE = 1024
JPEG_QUALITY = 80
MIN_BYTES = 300 * 1024  # smaller files are left alone
CACHE_SECONDS = "86400"


class Api:
    def __init__(self, base, key):
        self.base = base.rstrip("/")
        self.key = key

    def _req(self, method, path, body=None, headers=None, raw=False):
        h = {"apikey": self.key, "Authorization": f"Bearer {self.key}"}
        h.update(headers or {})
        data = body
        if body is not None and not isinstance(body, (bytes, bytearray)):
            data = json.dumps(body).encode()
            h.setdefault("Content-Type", "application/json")
        req = urllib.request.Request(self.base + path, data=data, method=method, headers=h)
        try:
            with urllib.request.urlopen(req, timeout=120) as r:
                out = r.read()
        except urllib.error.HTTPError as e:
            raise RuntimeError(f"{method} {path} -> {e.code}: {e.read()[:300]!r}") from None
        if raw:
            return out
        return json.loads(out) if out else None

    def list_objects(self):
        objs, offset = [], 0
        while True:
            page = self._req("POST", f"/storage/v1/object/list/{BUCKET}",
                             {"prefix": PREFIX, "limit": 1000, "offset": offset,
                              "sortBy": {"column": "name", "order": "asc"}})
            # Folders come back with id == null.
            objs += [o for o in page if o.get("id")]
            if len(page) < 1000:
                return objs
            offset += 1000

    def download(self, key):
        return self._req("GET", f"/storage/v1/object/{BUCKET}/{urllib.parse.quote(key)}", raw=True)

    def upload(self, key, data):
        self._req("POST", f"/storage/v1/object/{BUCKET}/{urllib.parse.quote(key)}", data,
                  {"Content-Type": "image/jpeg", "x-upsert": "true",
                   "cache-control": f"max-age={CACHE_SECONDS}"})

    def delete(self, keys):
        self._req("DELETE", f"/storage/v1/object/{BUCKET}", {"prefixes": keys})

    def items_by_object(self):
        rows = self._req("GET", "/rest/v1/item?select=barcode,image_object&image_object=not.is.null")
        refs = {}
        for r in rows:
            refs.setdefault(r["image_object"], []).append(r["barcode"])
        return refs

    def repoint(self, old_key, new_key):
        q = urllib.parse.quote(old_key, safe="")
        return self._req("PATCH", f"/rest/v1/item?image_object=eq.{q}",
                         {"image_object": new_key}, {"Prefer": "return=representation"})


def shrink(data):
    im = Image.open(io.BytesIO(data))
    im = ImageOps.exif_transpose(im)
    if im.mode in ("RGBA", "LA") or (im.mode == "P" and "transparency" in im.info):
        im = im.convert("RGBA")
        bg = Image.new("RGB", im.size, (255, 255, 255))
        bg.paste(im, mask=im.getchannel("A"))
        im = bg
    else:
        im = im.convert("RGB")
    im.thumbnail((MAX_SIDE, MAX_SIDE), Image.LANCZOS)
    out = io.BytesIO()
    im.save(out, "JPEG", quality=JPEG_QUALITY, optimize=True, progressive=True)
    return out.getvalue(), im.size


def kb(n):
    return f"{n / 1024:,.0f}KB"


def main():
    ap = argparse.ArgumentParser()
    ap.add_argument("--apply", action="store_true", help="write changes (default: dry run)")
    ap.add_argument("--delete-orphans", action="store_true",
                    help="also delete objects no item references")
    args = ap.parse_args()

    base = os.environ.get("CONSOLIDATOR_URL", "http://192.168.1.228:8000")
    key = os.environ.get("CONSOLIDATOR_SERVICE_KEY", "eyJhbGciOiJIUzI1NiIsInR5cCI6IkpXVCJ9.eyJyb2xlIjoic2VydmljZV9yb2xlIiwiaXNzIjoic3VwYWJhc2UiLCJpYXQiOjE3ODU2NjIyOTMsImV4cCI6MTk0MzM0MjI5M30.0OihickY9t8GFg8KL00nwWEE5aMXDEGyhz678IRq0Ng")
    if not key:
        sys.exit("Set CONSOLIDATOR_SERVICE_KEY (service_role key) first.")
    api = Api(base, key)

    objects = api.list_objects()
    refs = api.items_by_object()
    print(f"{len(objects)} objects in {BUCKET}/{PREFIX}, "
          f"{len(refs)} referenced by items. Mode: {'APPLY' if args.apply else 'DRY RUN'}\n")

    backup_dir = None
    if args.apply:
        backup_dir = f"item_images_backup_{time.strftime('%Y%m%d_%H%M%S')}"
        os.makedirs(backup_dir)

    before = after = done = skipped = failed = 0
    orphans = []
    for o in objects:
        obj_key = f"{PREFIX}/{o['name']}"
        size = (o.get("metadata") or {}).get("size", 0)
        if obj_key not in refs:
            orphans.append(obj_key)
            continue
        if size <= MIN_BYTES:
            skipped += 1
            continue

        stem = os.path.splitext(o["name"])[0]
        new_key = f"{PREFIX}/{stem}.jpg"
        try:
            original = api.download(obj_key)
            small, dims = shrink(original)
            before += len(original)
            after += len(small)
            print(f"{obj_key:40} {kb(len(original)):>9} -> {kb(len(small)):>7} "
                  f"{dims[0]}x{dims[1]}  -> {new_key}")
            if not args.apply:
                continue

            with open(os.path.join(backup_dir, o["name"]), "wb") as f:
                f.write(original)
            api.upload(new_key, small)
            if new_key != obj_key:
                api.repoint(obj_key, new_key)
                api.delete([obj_key])
            done += 1
        except Exception as e:  # keep going; the summary lists failures
            failed += 1
            print(f"  FAILED {obj_key}: {e}")

    print(f"\nLarge images: {kb(before)} -> {kb(after)}"
          f" ({(1 - after / before) * 100:.0f}% smaller)" if before else "\nNothing to shrink.")
    print(f"Rewritten: {done}  Small/skipped: {skipped}  Failed: {failed}  "
          f"Orphans (no item): {len(orphans)}")
    for k in orphans:
        print(f"  orphan {k}")

    if args.apply and args.delete_orphans and orphans:
        for o in orphans:
            with open(os.path.join(backup_dir, os.path.basename(o)), "wb") as f:
                f.write(api.download(o))
        api.delete(orphans)
        print(f"Deleted {len(orphans)} orphans (backed up).")
    if backup_dir:
        print(f"Originals backed up in {os.path.abspath(backup_dir)}")


if __name__ == "__main__":
    main()
