import os
import sys

from dotenv import load_dotenv
from supabase import create_client

# تحميل متغيرات البيئة (ملف .env بجوار الملف)
BASE_DIR = os.path.dirname(os.path.abspath(__file__))
load_dotenv(os.path.join(BASE_DIR, ".env"))

url = os.getenv("SUPABASE_URL")
key = os.getenv("SUPABASE_SECRET_KEY") or os.getenv("SUPABASE_SERVICE_KEY")

if not url or not key:
    raise RuntimeError("❌ لازم تضيف SUPABASE_URL و SUPABASE_SERVICE_KEY فى ملف .env")

supabase = create_client(url, key)

print("✅ اختبار تسجيل المحاولات")


def first(table, columns="id"):
    res = supabase.table(table).select(columns).limit(1).execute()
    data = res.data or []
    if not data:
        raise RuntimeError(f"❌ الجدول '{table}' فاضي — متدرس/أسئلة خلاصش")
    return data[0][columns.split(",")[0]] if "," not in columns else data[0]


try:
    # أول طالب وأول سؤال في القاعدة الجديدة
    student = supabase.table("students").select("id").limit(1).execute().data
    question = supabase.table("questions").select("id").limit(1).execute().data

    if not student:
        raise RuntimeError("❌ مفيش طلاب في جدول students — أدخل طالب الأول من /admin/students")
    if not question:
        raise RuntimeError("❌ مفيش أسئلة في جدول questions — أضف سؤال الأول من /admin/questions")

    STUDENT_ID = student[0]["id"]
    QUESTION_ID = question[0]["id"]
    print(f"student={STUDENT_ID}")
    print(f"question={QUESTION_ID}")

    # إضافة محاولة جديدة
    res = supabase.rpc("add_attempt", {
        "p_student_id": STUDENT_ID,
        "p_question_id": QUESTION_ID,
        "p_submitted_answer": "B",
        "p_revealed": False
    }).execute()
    print("Add attempt result:", res.data)

    # عرض محاولات الطالب
    res2 = supabase.rpc("get_attempts", {"p_student_id": STUDENT_ID}).execute()
    print("Attempts:", res2.data)

except Exception as e:
    print("❌ Error:", str(e))
    sys.exit(1)
