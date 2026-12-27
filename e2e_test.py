import json
import os
import subprocess
import sys
import time
import urllib.error
import urllib.request

from dotenv import load_dotenv
from supabase import create_client

BASE_DIR = os.path.dirname(os.path.abspath(__file__))
load_dotenv(os.path.join(BASE_DIR, ".env"))

ADMIN_API_KEY = os.getenv("ADMIN_API_KEY")
SUPABASE_URL = os.getenv("SUPABASE_URL")
SUPABASE_SERVICE_KEY = os.getenv("SUPABASE_SECRET_KEY") or os.getenv("SUPABASE_SERVICE_KEY")

if not SUPABASE_URL or not SUPABASE_SERVICE_KEY:
    print("❌ ناقص SUPABASE_URL / SUPABASE_SERVICE_KEY في .env")
    sys.exit(1)
if not ADMIN_API_KEY:
    print("❌ ناقص ADMIN_API_KEY في .env (يجب يطابق اللي على Render)")
    sys.exit(1)

# تشغيل السيرفر محليًا على منفّذ مؤقت
PORT = 8012
LOG = os.path.join(BASE_DIR, "e2e_test.log")

proc = subprocess.Popen(
    [sys.executable, "-m", "uvicorn", "mcp_server:app",
     "--host", "127.0.0.1", "--port", str(PORT)],
    cwd=BASE_DIR,
    stdout=open(LOG, "w"),
    stderr=subprocess.STDOUT,
    text=True,
)

try:
    # انتظر حتى يستجيب السيرفر
    base = f"http://127.0.0.1:{PORT}"
    for _ in range(30):
        try:
            urllib.request.urlopen(f"{base}/docs", timeout=2)
            break
        except Exception:
            time.sleep(1)
    else:
        print("❌ السيرفر ماشي شغال — شوف e2e_test.log")
        sys.exit(1)

    # أول درس في القاعدة
    sb = create_client(SUPABASE_URL, SUPABASE_SERVICE_KEY)
    rows = sb.table("lessons").select("course_id").limit(1).execute().data
    if not rows:
        print("❌ مفيش دروس في جدول lessons — أضف كورس/درس أولًا")
        sys.exit(1)
    cid = rows[0]["course_id"]
    print("COURSE_ID:", cid)

    req = urllib.request.Request(
        f"{base}/admin/courses/{cid}/lessons",
        headers={"x-api-key": ADMIN_API_KEY},
    )
    try:
        with urllib.request.urlopen(req, timeout=20) as resp:
            code = resp.status
            body = json.loads(resp.read().decode())
        print("HTTP STATUS:", code)
        lessons = body.get("lessons", [])
        print("LESSONS RETURNED:", len(lessons))
        for L in lessons[:3]:
            print("  id=%s type=%s video_path=%s video_url=%s" % (
                L.get("id"),
                L.get("video_type"),
                L.get("video_path"),
                (L.get("video_url") or "")[:55],
            ))
        all_have_url = all(L.get("video_url") for L in lessons)
        all_path_null = all(L.get("video_path") in (None, "") for L in lessons)
        print("ALL_HAVE_LEGACY_VIDEO_URL:", all_have_url)
        print("ALL_VIDEO_PATH_NULL:", all_path_null)
        print("READ_LOGIC_OK (returns legacy url, path null):", all_have_url and all_path_null)
    except urllib.error.HTTPError as e:
        print("HTTP ERROR:", e.code, e.read().decode()[:300])
        sys.exit(1)

except Exception as e:
    print("ERR:", str(e)[:300])
    sys.exit(1)
finally:
    proc.terminate()
    try:
        proc.wait(timeout=5)
    except Exception:
        proc.kill()
    print("TERMINATED")
