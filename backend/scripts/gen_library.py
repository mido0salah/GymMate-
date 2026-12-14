"""Generates migrations/0004_exercise_library.sql from the app's built-in
exercises and splits (lib/features/splits/splits_data.dart) plus extra library
exercises, so the app and the API share the same ids (slugs)."""
import re, pathlib, uuid

root = pathlib.Path(__file__).resolve().parents[2]
dart = (root / "lib/features/splits/splits_data.dart").read_text()

MUSCLE = {"legs": "quads", "abs": "abs", "chest": "chest", "shoulders": "shoulders", "traps": "traps",
          "triceps": "triceps", "back": "back", "biceps": "biceps"}
VIEW = {"squat": "side", "lunge": "side", "pushUp": "side", "frontRaise": "side", "legCurl": "side",
        "legExtension": "side", "crunch": "side"}
EQUIP = {"squat": "barbell", "lunge": "dumbbell", "leg_press": "machine", "rdl": "barbell", "calf_raise": "machine",
         "leg_curl": "machine", "leg_extension": "machine", "crunch": "bodyweight", "push_up": "bodyweight",
         "bench_press": "barbell", "incline_db": "dumbbell", "chest_fly": "dumbbell", "shoulder_press": "dumbbell",
         "lateral_raise": "dumbbell", "front_raise": "dumbbell", "shrugs": "dumbbell", "tricep_pushdown": "cable",
         "pull_up": "bodyweight", "lat_pulldown": "cable", "seated_row": "cable", "row": "barbell",
         "face_pull": "cable", "bicep_curl": "dumbbell"}
PRIMARY_FIX = {"rdl": "hamstrings", "calf_raise": "calves", "leg_curl": "hamstrings"}
ISOLATION = {"calf_raise", "leg_curl", "leg_extension", "crunch", "chest_fly", "lateral_raise", "front_raise", "shrugs",
             "tricep_pushdown", "face_pull", "bicep_curl"}

const_to_slug = {}
rows = []
for m in re.finditer(r"static const (\w+) = Exercise\(id: '(\w+)', nameEn: '([^']+)', nameAr: '([^']+)', muscle: '(\w+)'(?:, tracked: TrackedMovement\.(\w+))?\);", dart):
    const, slug, en, ar, muscle, tracked = m.groups()
    const_to_slug[const] = slug
    rows.append(dict(slug=slug, en=en, ar=ar, muscle=PRIMARY_FIX.get(slug, MUSCLE[muscle]), equip=EQUIP[slug],
                     mech="isolation" if slug in ISOLATION else "compound", tracked=tracked, view=VIEW.get(tracked, "front") if tracked else None))

EXTRA = [
    ("deadlift", "Deadlift", "ديدليفت", "back", "barbell", "compound"),
    ("front_squat", "Front Squat", "سكوات أمامي", "quads", "barbell", "compound"),
    ("goblet_squat", "Goblet Squat", "سكوات جوبلت", "quads", "dumbbell", "compound"),
    ("bulgarian_split_squat", "Bulgarian Split Squat", "سكوات بلغاري", "quads", "dumbbell", "compound"),
    ("hip_thrust", "Hip Thrust", "هيب ثرست", "glutes", "barbell", "compound"),
    ("hack_squat", "Hack Squat", "هاك سكوات", "quads", "machine", "compound"),
    ("seated_calf_raise", "Seated Calf Raise", "سمانة جالس", "calves", "machine", "isolation"),
    ("incline_bench_press", "Incline Bench Press", "بنش عالي بار", "chest", "barbell", "compound"),
    ("decline_bench_press", "Decline Bench Press", "بنش واطي بار", "chest", "barbell", "compound"),
    ("db_bench_press", "Dumbbell Bench Press", "بنش دمبل", "chest", "dumbbell", "compound"),
    ("cable_crossover", "Cable Crossover", "كروس كابل", "chest", "cable", "isolation"),
    ("chest_press_machine", "Chest Press Machine", "جهاز صدر", "chest", "machine", "compound"),
    ("dips", "Dips", "متوازي", "triceps", "bodyweight", "compound"),
    ("military_press", "Military Press", "ضغط كتف بار", "shoulders", "barbell", "compound"),
    ("arnold_press", "Arnold Press", "أرنولد برس", "shoulders", "dumbbell", "compound"),
    ("rear_delt_fly", "Rear Delt Fly", "كتف خلفي", "shoulders", "dumbbell", "isolation"),
    ("upright_row", "Upright Row", "سحب للدقن", "shoulders", "barbell", "compound"),
    ("db_row", "One-arm Dumbbell Row", "منشار دمبل", "back", "dumbbell", "compound"),
    ("t_bar_row", "T-Bar Row", "تي بار", "back", "barbell", "compound"),
    ("chin_up", "Chin-up", "عقلة مقلوبة", "back", "bodyweight", "compound"),
    ("straight_arm_pulldown", "Straight-arm Pulldown", "بول أوفر كابل", "back", "cable", "isolation"),
    ("back_extension", "Back Extension", "ظهر سفلي", "back", "bodyweight", "isolation"),
    ("hammer_curl", "Hammer Curl", "هامر", "biceps", "dumbbell", "isolation"),
    ("barbell_curl", "Barbell Curl", "باي بار", "biceps", "barbell", "isolation"),
    ("preacher_curl", "Preacher Curl", "باي ارتكاز", "biceps", "machine", "isolation"),
    ("skull_crusher", "Skull Crusher", "تراي بار نايم", "triceps", "barbell", "isolation"),
    ("overhead_tricep_extension", "Overhead Triceps Extension", "تراي خلف الرأس", "triceps", "dumbbell", "isolation"),
    ("close_grip_bench", "Close-grip Bench Press", "بنش ضيق", "triceps", "barbell", "compound"),
    ("wrist_curl", "Wrist Curl", "سواعد", "forearms", "dumbbell", "isolation"),
    ("plank", "Plank", "بلانك", "abs", "bodyweight", "isolation"),
    ("leg_raise", "Hanging Leg Raise", "رفع رجل معلق", "abs", "bodyweight", "isolation"),
    ("russian_twist", "Russian Twist", "تويست روسي", "abs", "bodyweight", "isolation"),
    ("cable_crunch", "Cable Crunch", "بطن كابل", "abs", "cable", "isolation"),
    ("kettlebell_swing", "Kettlebell Swing", "سوينج كيتل بل", "glutes", "kettlebell", "compound"),
    ("burpee", "Burpee", "بربي", "full_body", "bodyweight", "cardio"),
    ("treadmill", "Treadmill", "مشاية", "cardio", "machine", "cardio"),
    ("stationary_bike", "Stationary Bike", "عجلة", "cardio", "machine", "cardio"),
    ("rowing_machine", "Rowing Machine", "جهاز تجديف", "cardio", "machine", "cardio"),
    ("jump_rope", "Jump Rope", "نط حبل", "cardio", "other", "cardio"),
]
for slug, en, ar, muscle, equip, mech in EXTRA:
    rows.append(dict(slug=slug, en=en, ar=ar, muscle=muscle, equip=equip, mech=mech, tracked=None, view=None))

def q(s):
    return "NULL" if s is None else "'" + s.replace("'", "''") + "'"

out = ["-- Generated by scripts/gen_library.py: the GymMate exercise library and",
       "-- program templates. Slugs match the mobile app's exercise ids.", "",
       "INSERT INTO exercises (slug, name_en, name_ar, primary_muscle, equipment, mechanic, tracked_movement, camera_view) VALUES"]
out.append(",\n".join(f"  ({q(r['slug'])}, {q(r['en'])}, {q(r['ar'])}, {q(r['muscle'])}, {q(r['equip'])}, {q(r['mech'])}, {q(r['tracked'])}, {q(r['view'])})" for r in rows) + ";")
out.append("")

splits = re.split(r"\n  WorkoutSplit\(", dart.split("final List<WorkoutSplit> builtInSplits")[1])[1:]
LEVEL = {"beginner": "beginner", "intermediate": "intermediate", "advanced": "advanced"}
ns = uuid.UUID("6f1c3c2e-6a0b-4d0e-9a51-6d1b7f0a0001")
for s in splits:
    sid = re.search(r"id: '(\w+)'", s).group(1)
    en = re.search(r"nameEn: '([^']+)'", s).group(1)
    ar = re.search(r"nameAr: '([^']+)'", s).group(1)
    level = re.search(r"level: Level\.(\w+)", s).group(1)
    pid = uuid.uuid5(ns, sid)
    out.append(f"INSERT INTO workout_programs (id, source, title_en, title_ar, level) VALUES ('{pid}', 'template', {q(en)}, {q(ar)}, '{LEVEL[level]}');")
    for di, d in enumerate(re.finditer(r"SplitDay\(nameEn: '([^']+)', nameAr: '([^']+)', exercises: \[(.*?)\]\)", s, re.S)):
        den, dar, body = d.groups()
        did = uuid.uuid5(ns, f"{sid}/{di}")
        out.append(f"INSERT INTO workout_days (id, program_id, day_index, title_en, title_ar) VALUES ('{did}', '{pid}', {di}, {q(den)}, {q(dar)});")
        for pos, e in enumerate(re.finditer(r"PlannedExercise\(Exercises\.(\w+), sets: (\d+), reps: '([^']+)'\)", body)):
            const, sets, reps = e.groups()
            nums = [int(n) for n in re.findall(r"\d+", reps)]
            lo, hi = (nums[0], nums[-1]) if nums else (10, 10)
            out.append(f"INSERT INTO workout_exercises (day_id, exercise_id, position, target_sets, target_reps_min, target_reps_max, rest_seconds) "
                       f"SELECT '{did}', id, {pos}, {sets}, {lo}, {hi}, {150 if hi <= 8 else 90} FROM exercises WHERE slug = '{const_to_slug[const]}';")
pathlib.Path(root / "backend/migrations/0004_exercise_library.sql").write_text("\n".join(out) + "\n")
print(len(rows), "exercises,", len(splits), "templates")
