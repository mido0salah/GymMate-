import type { ColumnType, Generated, Insertable, Selectable, Updateable } from "kysely";

type Timestamp = ColumnType<Date, Date | string | undefined, Date | string>;
type Json = ColumnType<unknown, string | undefined, string>;

export interface UsersTable {
  id: string;
  email: string | null;
  phone: string | null;
  status: Generated<"active" | "suspended" | "deleted">;
  cohorts: Generated<string[]>;
  country: Generated<string>;
  created_at: Timestamp;
  updated_at: Timestamp;
  deleted_at: Date | null;
}

export interface ProfilesTable {
  user_id: string;
  display_name: Generated<string>;
  avatar_path: string | null;
  birth_date: ColumnType<Date | null, string | null | undefined, string | null>;
  sex: "male" | "female" | null;
  height_cm: ColumnType<string | null, number | null | undefined, number | null>;
  weight_kg: ColumnType<string | null, number | null | undefined, number | null>;
  goal: "lose_fat" | "build_muscle" | "tone" | "maintain" | null;
  activity_level: "sedentary" | "light" | "moderate" | "active" | "very_active" | null;
  experience: "beginner" | "intermediate" | "advanced" | null;
  language: Generated<"ar" | "en">;
  created_at: Timestamp;
  updated_at: Timestamp;
}

export interface GymsTable {
  id: Generated<string>;
  name: string;
  slug: string;
  owner_user_id: string;
  city: Generated<string>;
  currency: Generated<string>;
  status: Generated<"active" | "suspended" | "closed">;
  listed: Generated<boolean>;
  verification_status: Generated<"pending" | "verified" | "rejected">;
  verification_note: string | null;
  verified_at: Date | null;
  verified_by: string | null;
  logo_url: string | null;
  brand_color: string | null;
  tagline: Generated<string>;
  created_at: Timestamp;
  updated_at: Timestamp;
}

export interface GymBranchesTable {
  id: Generated<string>;
  gym_id: string;
  name: string;
  city: Generated<string>;
  address: Generated<string>;
  latitude: number | null;
  longitude: number | null;
  timezone: Generated<string>;
  opening_hours: Json;
  status: Generated<"active" | "closed">;
  qr_secret: Generated<string>;
  checkin_radius_m: Generated<number>;
  capacity: number | null;
  photo_urls: Generated<string[]>;
  created_at: Timestamp;
  updated_at: Timestamp;
}

export interface RolesTable {
  code: string;
  scope: "platform" | "gym" | "branch" | "self";
  rank: number;
  description: string;
}

export interface PermissionsTable {
  code: string;
  description: string;
}

export interface RolePermissionsTable {
  role_code: string;
  permission_code: string;
}

export interface UserRolesTable {
  id: Generated<string>;
  user_id: string;
  role_code: string;
  gym_id: string | null;
  branch_id: string | null;
  granted_by: string | null;
  created_at: Timestamp;
}

export interface AuditLogsTable {
  id: Generated<string>;
  actor_user_id: string | null;
  action: string;
  entity_type: string;
  entity_id: string | null;
  gym_id: string | null;
  before: Json | null;
  after: Json | null;
  ip: string | null;
  user_agent: string | null;
  request_id: string | null;
  created_at: Timestamp;
}

export interface FeatureFlagsTable {
  key: string;
  description: Generated<string>;
  enabled: Generated<boolean>;
  created_at: Timestamp;
  updated_at: Timestamp;
}

export interface FeatureFlagRulesTable {
  id: Generated<string>;
  flag_key: string;
  priority: Generated<number>;
  country: string | null;
  gym_id: string | null;
  cohort: string | null;
  min_app_version: string | null;
  max_app_version: string | null;
  percentage: number | null;
  enabled: boolean;
  created_at: Timestamp;
}

export interface PushDevicesTable {
  id: Generated<string>;
  user_id: string;
  token: string;
  platform: "android" | "ios" | "web";
  app_version: string | null;
  last_seen_at: Timestamp;
  created_at: Timestamp;
}

type Num = ColumnType<string, number | string, number | string>;
type NumNull = ColumnType<string | null, number | string | null | undefined, number | string | null>;
type DateStr = ColumnType<string, string, string>;

export interface ExercisesTable {
  id: Generated<string>;
  slug: string;
  name_en: string;
  name_ar: string;
  primary_muscle: string;
  secondary_muscles: Generated<string[]>;
  equipment: string;
  mechanic: Generated<string>;
  tracked_movement: string | null;
  camera_view: "front" | "side" | null;
  instructions_en: Generated<string>;
  instructions_ar: Generated<string>;
  created_by: string | null;
  created_at: Timestamp;
}

export interface WorkoutProgramsTable {
  id: Generated<string>;
  owner_user_id: string | null;
  created_by: string | null;
  source: "template" | "self" | "coach" | "ai";
  template_id: string | null;
  title_en: string;
  title_ar: string;
  level: "beginner" | "intermediate" | "advanced" | null;
  goal: "lose_fat" | "build_muscle" | "tone" | "maintain" | null;
  is_active: Generated<boolean>;
  version: Generated<number>;
  coach_client_id: Generated<string | null>;
  created_at: Timestamp;
  updated_at: Timestamp;
}

export interface WorkoutDaysTable {
  id: Generated<string>;
  program_id: string;
  day_index: number;
  title_en: string;
  title_ar: string;
}

export interface WorkoutExercisesTable {
  id: Generated<string>;
  day_id: string;
  exercise_id: string;
  position: number;
  target_sets: number;
  target_reps_min: number;
  target_reps_max: number;
  target_weight_kg: NumNull;
  rest_seconds: number | null;
  notes: Generated<string>;
}

export interface WorkoutSessionsTable {
  id: Generated<string>;
  user_id: string;
  client_id: string;
  program_id: string | null;
  day_id: string | null;
  gym_id: string | null;
  started_at: Timestamp;
  ended_at: ColumnType<Date | null, Date | string | null | undefined, Date | string | null>;
  perceived_effort: number | null;
  notes: Generated<string>;
  created_at: Timestamp;
  updated_at: Timestamp;
}

export interface WorkoutSetsTable {
  id: Generated<string>;
  session_id: string;
  exercise_id: string;
  set_index: number;
  reps: number | null;
  weight_kg: NumNull;
  duration_s: number | null;
  rpe: NumNull;
  is_warmup: Generated<boolean>;
  ai_reps: number | null;
  ai_bad_reps: number | null;
  ai_form_score: number | null;
  ai_confidence: NumNull;
  ai_model: string | null;
  completed_at: ColumnType<Date | null, Date | string | null | undefined, Date | string | null>;
}

export interface PersonalRecordsTable {
  id: Generated<string>;
  user_id: string;
  exercise_id: string;
  kind: "estimated_1rm" | "max_weight" | "max_reps" | "max_volume";
  value: Num;
  session_id: string | null;
  achieved_at: Timestamp;
  created_at: Timestamp;
}

export interface MeasurementsTable {
  id: Generated<string>;
  user_id: string;
  measured_on: DateStr;
  weight_kg: NumNull;
  body_fat_pct: NumNull;
  waist_cm: NumNull;
  chest_cm: NumNull;
  hips_cm: NumNull;
  arm_cm: NumNull;
  thigh_cm: NumNull;
  notes: Generated<string>;
  created_at: Timestamp;
}

export interface ProgressPhotosTable {
  id: Generated<string>;
  user_id: string;
  storage_path: string;
  content_type: string;
  bytes: number;
  pose: Generated<"front" | "side" | "back" | "other">;
  taken_on: DateStr;
  visibility: Generated<"private" | "coaches" | "gym_coaches" | "public">;
  status: Generated<"pending" | "ready">;
  created_at: Timestamp;
}

export interface CoachProfilesTable {
  user_id: string;
  display_name: string;
  headline: Generated<string>;
  bio: Generated<string>;
  specialties: Generated<string[]>;
  languages: Generated<string[]>;
  modes: Generated<string[]>;
  years_experience: Generated<number>;
  city: Generated<string>;
  avatar_path: string | null;
  status: Generated<"draft" | "published" | "suspended">;
  verified_at: Date | null;
  verified_by: string | null;
  max_clients: Generated<number>;
  rating_avg: Generated<string>;
  rating_count: Generated<number>;
  created_at: Timestamp;
  updated_at: Timestamp;
  intake_questions: Json;
  payment_instructions: Generated<string>;
  last_receipt_no: Generated<number>;
  slug: string | null;
  instagram: Generated<string>;
  whatsapp: Generated<string>;
}

export interface CoachReviewsTable {
  id: Generated<string>;
  coach_user_id: string;
  client_user_id: string;
  coach_client_id: string | null;
  rating: number;
  body: Generated<string>;
  coach_reply: string | null;
  replied_at: Date | null;
  hidden_at: Date | null;
  hidden_by: string | null;
  created_at: Timestamp;
  updated_at: Timestamp;
}

export type TransformationStatus = "draft" | "pending_consent" | "published" | "declined" | "withdrawn" | "removed";
export interface CoachTransformationsTable {
  id: Generated<string>;
  coach_user_id: string;
  client_user_id: string;
  title: string;
  story: Generated<string>;
  weeks: number | null;
  weight_change_kg: string | number | null;
  before_path: string;
  after_path: string;
  status: Generated<TransformationStatus>;
  show_name: Generated<boolean>;
  consented_at: Date | null;
  created_at: Timestamp;
  updated_at: Timestamp;
}

export interface CoachCertificationsTable {
  id: Generated<string>;
  coach_user_id: string;
  title: string;
  issuer: string;
  issued_on: ColumnType<string | null, string | null | undefined, string | null>;
  storage_path: string | null;
  status: Generated<"pending" | "approved" | "rejected">;
  review_note: string | null;
  reviewed_by: string | null;
  reviewed_at: Date | null;
  created_at: Timestamp;
}

export interface CoachClientsTable {
  id: Generated<string>;
  coach_user_id: string;
  client_user_id: string;
  mode: "online" | "in_gym";
  status: Generated<"pending" | "active" | "paused" | "ended" | "declined">;
  source: "invite" | "request" | "marketplace" | "gym";
  gym_id: string | null;
  started_at: Date | null;
  ended_at: Date | null;
  ended_by: string | null;
  tags: Generated<string[]>;
  created_at: Timestamp;
  updated_at: Timestamp;
}

export interface CoachClientNotesTable {
  id: Generated<string>;
  coach_user_id: string;
  client_user_id: string;
  body: string;
  pinned: Generated<boolean>;
  created_at: Timestamp;
  updated_at: Timestamp;
}

export type CoachPaymentMethod = "cash" | "instapay" | "wallet" | "bank_transfer" | "other";
export interface CoachClientPaymentsTable {
  id: Generated<string>;
  coach_user_id: string;
  client_user_id: string;
  amount: Num;
  method: CoachPaymentMethod;
  paid_on: DateStr;
  covers_from: DateStr;
  covers_to: DateStr;
  note: Generated<string>;
  receipt_no: number | null;
  created_at: Timestamp;
  voided_at: Date | null;
  void_reason: string | null;
}

export interface CoachLibraryProgramsTable {
  id: Generated<string>;
  coach_user_id: string;
  title_en: string;
  title_ar: string;
  level: "beginner" | "intermediate" | "advanced" | null;
  goal: "lose_fat" | "build_muscle" | "tone" | "maintain" | null;
  days: Json;
  times_assigned: Generated<number>;
  created_at: Timestamp;
  updated_at: Timestamp;
}

export interface CoachMealPlansTable {
  id: Generated<string>;
  coach_client_id: string;
  coach_user_id: string;
  client_user_id: string;
  title: string;
  kcal: number;
  protein_g: number;
  carbs_g: number;
  fat_g: number;
  water_l: NumNull;
  notes: Generated<string>;
  meals: Json;
  is_active: Generated<boolean>;
  version: Generated<number>;
  created_at: Timestamp;
  updated_at: Timestamp;
}

export interface MealPlanChecksTable {
  plan_id: string;
  on_date: DateStr;
  meal_index: number;
  created_at: Timestamp;
}

export interface CoachLibraryMealPlansTable {
  id: Generated<string>;
  coach_user_id: string;
  title: string;
  kcal: number;
  protein_g: number;
  carbs_g: number;
  fat_g: number;
  water_l: NumNull;
  notes: Generated<string>;
  meals: Json;
  times_assigned: Generated<number>;
  created_at: Timestamp;
  updated_at: Timestamp;
}

export interface CoachIntakesTable {
  coach_client_id: string;
  answers: Json;
  submitted_at: Timestamp;
  updated_at: Timestamp;
}

export interface CoachDiscountCodesTable {
  id: Generated<string>;
  coach_user_id: string;
  code: string;
  kind: "percent" | "amount";
  value: Num;
  package_ids: Generated<string[]>;
  ends_on: string | null;
  max_uses: number | null;
  uses: Generated<number>;
  status: Generated<"active" | "archived">;
  created_at: Timestamp;
}

export interface CoachCheckinsTable {
  id: Generated<string>;
  coach_client_id: string;
  week_start: DateStr;
  weight_kg: NumNull;
  adherence_pct: number | null;
  energy: number | null;
  sleep_hours: NumNull;
  notes: Generated<string>;
  coach_reply: string | null;
  replied_at: Date | null;
  created_at: Timestamp;
  updated_at: Timestamp;
}

export interface ConversationsTable {
  id: Generated<string>;
  kind: Generated<"coach_client" | "gym_member" | "support">;
  coach_client_id: string | null;
  last_message_at: Date | null;
  created_at: Timestamp;
}

export interface ConversationMembersTable {
  conversation_id: string;
  user_id: string;
  can_write: Generated<boolean>;
  last_read_at: Timestamp;
}

export interface MessagesTable {
  id: Generated<string>;
  conversation_id: string;
  sender_id: string | null;
  client_id: string;
  body: string;
  created_at: Timestamp;
  attachment_kind: "voice" | "image" | "video" | null;
  attachment_path: string | null;
  attachment_mime: string | null;
  attachment_bytes: number | null;
  duration_s: number | null;
}

export interface CoachHabitsTable {
  id: Generated<string>;
  coach_client_id: string;
  coach_user_id: string;
  client_user_id: string;
  title: string;
  kind: "check" | "count";
  target: Generated<string>;
  unit: Generated<string>;
  status: Generated<"active" | "archived">;
  created_at: Timestamp;
  updated_at: Timestamp;
}

export interface HabitChecksTable {
  habit_id: string;
  on_date: DateStr;
  value: string | number;
}

export type AutomationKind = "welcome" | "inactive" | "checkin_day" | "milestone";
export interface CoachAutomationsTable {
  coach_user_id: string;
  kind: AutomationKind;
  enabled: Generated<boolean>;
  param: Generated<number>;
  body: string;
  updated_at: Timestamp;
}

export interface CoachAutomationSendsTable {
  coach_client_id: string;
  kind: string;
  period_key: string;
  sent_at: Timestamp;
}

export type MembershipStatus = "pending" | "active" | "frozen" | "expired" | "cancelled" | "suspended";
export interface MembershipPlansTable {
  id: Generated<string>;
  gym_id: string;
  name_en: string;
  name_ar: string;
  duration_days: number;
  price: Num;
  max_freeze_days: Generated<number>;
  visit_limit: number | null;
  status: Generated<"active" | "archived">;
  sell_online: Generated<boolean>;
  created_at: Timestamp;
  updated_at: Timestamp;
}
export interface GymMembersTable {
  id: Generated<string>;
  gym_id: string;
  user_id: string | null;
  home_branch_id: string | null;
  full_name: string;
  phone: string | null;
  join_code: string;
  notes: Generated<string>;
  status: Generated<"active" | "banned" | "removed">;
  gender: "male" | "female" | null;
  birth_date: string | null;
  emergency_phone: string | null;
  national_id: string | null;
  referral_code: string | null;
  photo_path: string | null;
  follow_up_on: string | null;
  created_by: string | null;
  created_at: Timestamp;
  updated_at: Timestamp;
}
export interface MembershipsTable {
  id: Generated<string>;
  gym_id: string;
  member_id: string;
  plan_id: string;
  status: Generated<MembershipStatus>;
  starts_on: DateStr;
  ends_on: DateStr;
  price: Num;
  amount_paid: ColumnType<string, number | string | undefined, number | string>;
  visits_used: Generated<number>;
  visit_limit: number | null;
  max_freeze_days: Generated<number>;
  freeze_days_used: Generated<number>;
  frozen_on: ColumnType<string | null, string | null | undefined, string | null>;
  freeze_until: ColumnType<string | null, string | null | undefined, string | null>;
  status_reason: string | null;
  created_by: string | null;
  list_price: NumNull;
  discount: ColumnType<string, number | string | undefined, number | string>;
  discount_reason: string | null;
  points_discount: ColumnType<string, number | string | undefined, number | string>;
  offer_id: string | null;
  balance_due_on: string | null;
  created_at: Timestamp;
  updated_at: Timestamp;
}
export interface MembershipEventsTable {
  id: Generated<string>;
  membership_id: string;
  from_status: string | null;
  to_status: string;
  reason: string | null;
  actor_user_id: string | null;
  created_at: Timestamp;
}
export interface GymPaymentsTable {
  id: Generated<string>;
  gym_id: string;
  branch_id: string | null;
  membership_id: string | null;
  member_id: string | null;
  amount: Num;
  method: "cash" | "card" | "wallet" | "bank_transfer" | "online";
  note: Generated<string>;
  received_by: string | null;
  /** Set by a trigger: the gym's next receipt number. */
  receipt_no: Generated<number>;
  pt_subscription_id: string | null;
  sale_id: string | null;
  created_at: Timestamp;
}
export interface GymOffersTable {
  id: Generated<string>;
  gym_id: string;
  name: string;
  code: string | null;
  kind: "percent" | "amount";
  value: Num;
  plan_ids: Generated<string[]>;
  starts_on: string | null;
  ends_on: string | null;
  max_uses: number | null;
  uses: Generated<number>;
  status: Generated<"active" | "archived">;
  created_by: string | null;
  created_at: Timestamp;
}
export interface GymReceiptCountersTable {
  gym_id: string;
  last_no: number;
}
export type ExpenseCategory = "rent" | "salaries" | "utilities" | "maintenance" | "equipment" | "marketing" | "supplies" | "other";
export interface GymExpensesTable {
  id: Generated<string>;
  gym_id: string;
  branch_id: string | null;
  category: ExpenseCategory;
  amount: Num;
  method: "cash" | "card" | "wallet" | "bank_transfer";
  spent_on: string;
  note: Generated<string>;
  created_by: string | null;
  created_at: Timestamp;
  voided_at: Date | null;
  voided_by: string | null;
  void_reason: string | null;
}
export type LeadSource = "walk_in" | "facebook" | "instagram" | "tiktok" | "whatsapp" | "referral" | "website" | "app" | "other";
export type LeadStatus = "new" | "contacted" | "trial" | "won" | "lost";
export interface GymLeadsTable {
  id: Generated<string>;
  gym_id: string;
  branch_id: string | null;
  full_name: string;
  phone: string | null;
  source: Generated<LeadSource>;
  interest_plan_id: string | null;
  status: Generated<LeadStatus>;
  lost_reason: string | null;
  assigned_to: string | null;
  next_follow_up_on: string | null;
  trial_on: string | null;
  notes: Generated<string>;
  member_id: string | null;
  won_at: Date | null;
  created_by: string | null;
  created_at: Timestamp;
  updated_at: Timestamp;
}
export type ContactKind = "call" | "whatsapp" | "visit" | "trial" | "note";
export type ContactOutcome = "reached" | "no_answer" | "interested" | "not_interested" | "will_join" | "will_renew" | "not_renewing";
export interface GymContactsTable {
  id: Generated<string>;
  gym_id: string;
  lead_id: string | null;
  member_id: string | null;
  kind: ContactKind;
  outcome: ContactOutcome | null;
  note: Generated<string>;
  next_follow_up_on: string | null;
  created_by: string | null;
  created_at: Timestamp;
}
export type BroadcastSegment = "all" | "active" | "expiring" | "expired" | "frozen" | "owing" | "no_visit_14";
export interface GymBroadcastsTable {
  id: Generated<string>;
  gym_id: string;
  segment: BroadcastSegment;
  title: string;
  body: string;
  audience: number;
  delivered: number;
  created_by: string | null;
  created_at: Timestamp;
}
export interface GymClassesTable {
  id: Generated<string>;
  gym_id: string;
  branch_id: string;
  name: string;
  description: Generated<string>;
  coach_user_id: string | null;
  coach_name: string | null;
  weekday: number;
  starts_at: string;
  duration_min: Generated<number>;
  capacity: number;
  book_ahead_days: Generated<number>;
  cancel_cutoff_min: Generated<number>;
  gender: "male" | "female" | null;
  status: Generated<"active" | "archived">;
  created_at: Timestamp;
}
export type ClassBookingStatus = "booked" | "waitlist" | "cancelled" | "attended" | "no_show";
export interface GymClassBookingsTable {
  id: Generated<string>;
  gym_id: string;
  class_id: string;
  class_date: string;
  member_id: string;
  status: ClassBookingStatus;
  late_cancel: Generated<boolean>;
  booked_by: string | null;
  created_at: Timestamp;
  waitlisted_at: Date | null;
  promoted_at: Date | null;
  cancelled_at: Date | null;
  marked_by: string | null;
}
export interface GymClassCancellationsTable {
  class_id: string;
  class_date: string;
  reason: Generated<string>;
  created_by: string | null;
  created_at: Timestamp;
}
export interface GymPtPackagesTable {
  id: Generated<string>;
  gym_id: string;
  name_en: string;
  name_ar: string;
  sessions: number;
  price: Num;
  valid_days: number;
  status: Generated<"active" | "archived">;
  coach_share_pct: ColumnType<string, number | string | undefined, number | string>;
  created_at: Timestamp;
}
export interface GymPtSubscriptionsTable {
  id: Generated<string>;
  gym_id: string;
  branch_id: string | null;
  member_id: string;
  package_id: string | null;
  name_en: string;
  name_ar: string;
  coach_user_id: string | null;
  sessions_total: number;
  sessions_used: Generated<number>;
  price: Num;
  amount_paid: ColumnType<string, number | string | undefined, number | string>;
  starts_on: string;
  ends_on: string;
  status: Generated<"active" | "finished" | "expired" | "cancelled">;
  cancel_reason: string | null;
  coach_share_pct: ColumnType<string, number | string | undefined, number | string>;
  created_by: string | null;
  created_at: Timestamp;
}
type Dec = ColumnType<string | null, number | string | null | undefined, number | string | null>;
export interface GymPtAssessmentsTable {
  id: Generated<string>;
  gym_id: string;
  member_id: string;
  coach_user_id: string | null;
  kind: Generated<"initial" | "check">;
  taken_on: string;
  weight_kg: Dec;
  body_fat_pct: Dec;
  muscle_kg: Dec;
  waist_cm: Dec;
  chest_cm: Dec;
  hips_cm: Dec;
  arm_cm: Dec;
  thigh_cm: Dec;
  resting_hr: number | null;
  goals: Generated<string>;
  injuries: Generated<string>;
  notes: Generated<string>;
  created_by: string | null;
  created_at: Timestamp;
}
export interface GymPtSessionsTable {
  id: Generated<string>;
  gym_id: string;
  subscription_id: string;
  coach_user_id: string | null;
  scheduled_at: Date | string;
  duration_min: Generated<number>;
  status: Generated<"scheduled" | "done" | "no_show" | "cancelled">;
  note: Generated<string>;
  marked_by: string | null;
  marked_at: Date | null;
  created_by: string | null;
  created_at: Timestamp;
}
export interface GymCashClosesTable {
  id: Generated<string>;
  gym_id: string;
  branch_id: string | null;
  closed_by: string;
  period_start: Date | string;
  period_end: Date | string;
  totals: Json;
  expected_cash: Num;
  counted_cash: Num;
  difference: ColumnType<string, never, never>;
  note: Generated<string>;
  created_at: Timestamp;
}
export type CheckInResult =
  | "ok" | "duplicate" | "no_membership" | "expired" | "frozen" | "suspended" | "not_started" | "visit_limit" | "invalid_code" | "too_far" | "banned";
export interface CheckInsTable {
  id: Generated<string>;
  gym_id: string;
  branch_id: string;
  member_id: string | null;
  membership_id: string | null;
  method: "member_qr" | "branch_qr" | "manual";
  result: CheckInResult;
  device: Json;
  staff_user_id: string | null;
  created_at: Timestamp;
}
export interface NotificationsTable {
  id: Generated<string>;
  user_id: string;
  type: string;
  title_en: string;
  title_ar: string;
  body_en: Generated<string>;
  body_ar: Generated<string>;
  data: Json;
  dedupe_key: string | null;
  read_at: Date | null;
  pushed_at: Date | null;
  created_at: Timestamp;
}

export type Money = ColumnType<string, number | string, number | string>;
export interface CoachPackagesTable {
  id: Generated<string>;
  coach_user_id: string;
  title_en: string;
  title_ar: string;
  description: Generated<string>;
  mode: Generated<"online" | "in_gym">;
  duration_days: number;
  price: Money;
  status: Generated<"active" | "archived">;
  created_at: Timestamp;
  updated_at: Timestamp;
}
export type OrderStatus = "pending" | "paid" | "failed" | "expired" | "refunded";
export interface OrdersTable {
  id: Generated<string>;
  user_id: string;
  kind: "coach_package" | "gym_plan" | "shop" | "premium" | "pass";
  coach_package_id: string | null;
  plan_id: string | null;
  pass_plan_id: ColumnType<string | null, string | null | undefined, string | null>;
  payee_type: "coach" | "gym" | "seller" | "platform";
  payee_id: string;
  title: string;
  amount: Money;
  currency: Generated<string>;
  commission_rate: Money;
  commission_amount: Money;
  payee_amount: Money;
  status: Generated<OrderStatus>;
  provider: "paymob" | "test";
  provider_ref: string | null;
  provider_txn_id: string | null;
  checkout_url: string | null;
  idempotency_key: string;
  failure_reason: string | null;
  paid_at: Date | null;
  refunded_at: Date | null;
  fulfilled_ref: string | null;
  list_amount: ColumnType<string | null, number | string | null | undefined, number | string | null>;
  discount_code_id: string | null;
  gym_offer_id: Generated<string | null>;
  partner_gym_id: string | null;
  partner_amount: ColumnType<string, number | string | undefined, number | string>;
  created_at: Timestamp;
  updated_at: Timestamp;
}
export interface GymPickupPointsTable {
  branch_id: string;
  gym_id: string;
  enabled: Generated<boolean>;
  capacity: Generated<number>;
  note: Generated<string>;
  created_at: Timestamp;
  updated_at: Timestamp;
}
export interface GymCoachPartnersTable {
  gym_id: string;
  coach_user_id: string;
  note: Generated<string>;
  status: Generated<"active" | "ended">;
  ended_by: "gym" | "coach" | null;
  created_by: string | null;
  created_at: Timestamp;
  updated_at: Timestamp;
}
export type EquipmentKind = "barbell" | "dumbbell" | "machine" | "cable" | "bodyweight" | "kettlebell" | "band" | "smith" | "cardio" | "other";
export interface GymEquipmentTable {
  id: Generated<string>;
  gym_id: string;
  branch_id: string | null;
  name: string;
  kind: EquipmentKind;
  quantity: Generated<number>;
  status: Generated<"working" | "out_of_order" | "retired">;
  issue: Generated<string>;
  reported_by: string | null;
  reported_at: Date | null;
  service_every_days: number | null;
  last_serviced_on: ColumnType<string | null, string | null | undefined, string | null>;
  note: Generated<string>;
  created_by: string | null;
  created_at: Timestamp;
  updated_at: Timestamp;
}
export interface GymRewardSettingsTable {
  gym_id: string;
  enabled: Generated<boolean>;
  points_per_visit: Generated<number>;
  referrer_points: Generated<number>;
  friend_points: Generated<number>;
  point_value: ColumnType<string, number | string | undefined, number | string>;
  max_redeem_pct: Generated<number>;
  min_redeem: Generated<number>;
  updated_by: string | null;
  created_at: Timestamp;
  updated_at: Timestamp;
}
export interface GymReferralsTable {
  id: Generated<string>;
  gym_id: string;
  referrer_member_id: string;
  friend_member_id: string;
  status: Generated<"pending" | "rewarded">;
  created_by: string | null;
  created_at: Timestamp;
  rewarded_at: Date | null;
}
export interface GymPointsTable {
  id: Generated<string>;
  gym_id: string;
  member_id: string;
  kind: "visit" | "referral" | "friend_bonus" | "redeem" | "adjust";
  points: number;
  ref_key: string | null;
  note: Generated<string>;
  created_by: string | null;
  created_at: Timestamp;
}
export interface PremiumPeriodsTable {
  id: Generated<string>;
  user_id: string;
  order_id: string;
  starts_on: ColumnType<string, string, string>;
  ends_on: ColumnType<string, string, string>;
  status: Generated<"active" | "refunded">;
  created_at: Timestamp;
}
export interface PaymentEventsTable {
  id: Generated<string>;
  provider: string;
  order_id: string | null;
  txn_id: string | null;
  type: string;
  success: boolean | null;
  verified: boolean;
  payload: Json;
  received_at: Timestamp;
}
export interface CoachSubscriptionsTable {
  id: Generated<string>;
  coach_client_id: string;
  package_id: string;
  order_id: string;
  starts_on: DateStr;
  ends_on: DateStr;
  status: Generated<"active" | "ended" | "refunded">;
  created_at: Timestamp;
}
export interface PassPlansTable {
  id: Generated<string>;
  name_en: string;
  name_ar: string;
  credits: number;
  duration_days: Generated<number>;
  price: Money;
  status: Generated<"active" | "archived">;
  created_at: Timestamp;
  updated_at: Timestamp;
}
export interface PassPartnersTable {
  gym_id: string;
  status: Generated<"pending" | "active" | "paused" | "rejected">;
  requested_payout: Money;
  note: Generated<string>;
  credits_per_visit: number | null;
  payout_per_visit: ColumnType<string | null, number | string | null | undefined, number | string | null>;
  review_note: string | null;
  approved_at: Date | null;
  reviewed_by: string | null;
  access_from: ColumnType<string | null, string | null | undefined, string | null>;
  access_to: ColumnType<string | null, string | null | undefined, string | null>;
  daily_capacity: ColumnType<number | null, number | null | undefined, number | null>;
  created_at: Timestamp;
  updated_at: Timestamp;
}
export interface PassBlackoutsTable {
  gym_id: string;
  on_date: DateStr;
  reason: Generated<string>;
  created_by: string | null;
  created_at: Timestamp;
}
export interface PassSubscriptionsTable {
  id: Generated<string>;
  user_id: string;
  plan_id: string;
  order_id: string | null;
  corporate_contract_id: ColumnType<string | null, string | null | undefined, string | null>;
  starts_on: DateStr;
  ends_on: DateStr;
  credits_total: number;
  credits_used: Generated<number>;
  status: Generated<"active" | "refunded" | "revoked">;
  created_at: Timestamp;
}
export interface PassVisitsTable {
  id: Generated<string>;
  user_id: string;
  subscription_id: string;
  gym_id: string;
  branch_id: string;
  visited_on: DateStr;
  credits: number;
  payout_amount: Money;
  device: Json;
  created_at: Timestamp;
}
export type AccountType = "coach" | "gym" | "seller" | "platform";
export interface LedgerEntriesTable {
  id: Generated<string>;
  account_type: AccountType;
  account_id: string | null;
  order_id: string | null;
  payout_id: string | null;
  pass_visit_id: ColumnType<string | null, string | null | undefined, string | null>;
  kind: "sale" | "commission" | "refund" | "payout" | "payout_reversal" | "pass_visit";
  amount: Money;
  available_at: Timestamp;
  created_at: Timestamp;
}
export interface PayoutsTable {
  id: Generated<string>;
  account_type: "coach" | "gym" | "seller";
  account_id: string;
  amount: Money;
  method: "instapay" | "bank_transfer" | "mobile_wallet";
  destination: string;
  status: Generated<"requested" | "paid" | "rejected">;
  reference: string | null;
  note: string | null;
  requested_by: string | null;
  reviewed_by: string | null;
  reviewed_at: Date | null;
  created_at: Timestamp;
  updated_at: Timestamp;
}
export interface AiRequestsTable {
  id: Generated<string>;
  user_id: string | null;
  feature: "meal_plan" | "program" | "ask" | "food_estimate";
  model: string | null;
  status: "ok" | "refused" | "invalid" | "error" | "limited";
  input_tokens: Generated<number>;
  output_tokens: Generated<number>;
  latency_ms: Generated<number>;
  created_at: Timestamp;
}
export interface AiMealPlansTable {
  id: Generated<string>;
  user_id: string;
  request: Json;
  plan: Json;
  model: string;
  created_at: Timestamp;
}
export interface FormSessionsTable {
  id: Generated<string>;
  user_id: string;
  client_id: string;
  workout_session_id: string | null;
  exercise_id: string | null;
  movement: string;
  reps: number;
  bad_reps: number;
  avg_confidence: string | null;
  duration_s: Generated<number>;
  issues: Json;
  model: string;
  created_at: Timestamp;
}
export interface SellersTable {
  id: Generated<string>;
  owner_user_id: string;
  name: string;
  phone: string;
  city: string;
  license_no: string;
  shipping_fee: ColumnType<string, number | string | undefined, number | string>;
  pickup_fee: ColumnType<string, number | string | undefined, number | string>;
  status: Generated<"pending" | "approved" | "rejected" | "suspended">;
  review_note: string | null;
  reviewed_by: string | null;
  reviewed_at: Date | null;
  created_at: Timestamp;
  updated_at: Timestamp;
}
export type ProductCategory = "protein" | "creatine" | "pre_workout" | "vitamins" | "snacks" | "gear" | "apparel" | "other";
export interface ProductsTable {
  id: Generated<string>;
  seller_id: string;
  title_en: string;
  title_ar: string;
  description: Generated<string>;
  category: ProductCategory;
  brand: Generated<string>;
  price: Money;
  stock: Generated<number>;
  image_path: string | null;
  status: Generated<"active" | "archived" | "blocked">;
  created_at: Timestamp;
  updated_at: Timestamp;
}
export type ShopStatus = "awaiting_payment" | "paid" | "preparing" | "shipped" | "at_gym" | "delivered" | "cancelled" | "refunded";
export interface ShopOrdersTable {
  id: Generated<string>;
  order_id: string;
  user_id: string;
  seller_id: string;
  status: Generated<ShopStatus>;
  items_total: Money;
  shipping_fee: Money;
  ship_name: string;
  ship_phone: string;
  ship_city: string | null;
  ship_address: string | null;
  tracking: string | null;
  stock_released: Generated<boolean>;
  fulfilment: Generated<"delivery" | "gym_pickup">;
  pickup_gym_id: string | null;
  pickup_branch_id: string | null;
  pickup_code: string | null;
  pickup_attempts: Generated<number>;
  arrived_at: Date | null;
  arrived_by: string | null;
  collected_by: string | null;
  shipped_at: Date | null;
  delivered_at: Date | null;
  created_at: Timestamp;
  updated_at: Timestamp;
}
export interface ShopOrderItemsTable {
  shop_order_id: string;
  product_id: string;
  title: string;
  unit_price: Money;
  quantity: number;
}
export interface PostsTable {
  id: Generated<string>;
  author_user_id: string;
  gym_id: string | null;
  kind: Generated<"text" | "workout" | "record" | "progress">;
  body: Generated<string>;
  attachment: ColumnType<unknown | null, string | null | undefined, string | null>;
  like_count: Generated<number>;
  comment_count: Generated<number>;
  status: Generated<"visible" | "hidden" | "removed">;
  created_at: Timestamp;
  updated_at: Timestamp;
}
export interface PostLikesTable {
  post_id: string;
  user_id: string;
  created_at: Timestamp;
}
export interface PostCommentsTable {
  id: Generated<string>;
  post_id: string;
  author_user_id: string;
  body: string;
  status: Generated<"visible" | "hidden" | "removed">;
  created_at: Timestamp;
}
export interface FollowsTable {
  follower_id: string;
  followee_id: string;
  created_at: Timestamp;
}
export interface UserBlocksTable {
  blocker_id: string;
  blocked_id: string;
  created_at: Timestamp;
}
export interface ContentReportsTable {
  id: Generated<string>;
  reporter_id: string;
  target_type: "post" | "comment" | "user";
  target_id: string;
  reason: "spam" | "harassment" | "nudity" | "hate" | "dangerous_advice" | "selling" | "other";
  note: Generated<string>;
  status: Generated<"open" | "actioned" | "dismissed">;
  reviewed_by: string | null;
  reviewed_at: Date | null;
  created_at: Timestamp;
}
export interface GymStaffPayTable {
  gym_id: string;
  user_id: string;
  monthly_salary: ColumnType<string, number | string | undefined, number | string>;
  hourly_rate: ColumnType<string, number | string | undefined, number | string>;
  pt_commission_pct: ColumnType<string, number | string | undefined, number | string>;
  class_rate: ColumnType<string, number | string | undefined, number | string>;
  updated_by: string | null;
  updated_at: Timestamp;
}
export interface GymShiftsTable {
  id: Generated<string>;
  gym_id: string;
  branch_id: string | null;
  user_id: string;
  starts_at: Date | string;
  ends_at: Date | string;
  note: Generated<string>;
  created_by: string | null;
  created_at: Timestamp;
}
export interface GymStaffAttendanceTable {
  id: Generated<string>;
  gym_id: string;
  branch_id: string | null;
  user_id: string;
  shift_id: string | null;
  clock_in: Date | string;
  clock_out: Date | string | null;
  late_min: Generated<number>;
  method: Generated<"app" | "manual">;
  note: Generated<string>;
  edited_by: string | null;
  created_at: Timestamp;
}
export interface GymPayrollAdjustmentsTable {
  id: Generated<string>;
  gym_id: string;
  user_id: string;
  month: string;
  kind: "bonus" | "deduction" | "advance";
  amount: Num;
  note: Generated<string>;
  expense_id: string | null;
  created_by: string | null;
  created_at: Timestamp;
}
export interface GymPayrollPaymentsTable {
  id: Generated<string>;
  gym_id: string;
  user_id: string;
  month: string;
  amount: Num;
  breakdown: Json;
  method: "cash" | "card" | "wallet" | "bank_transfer";
  expense_id: string | null;
  created_by: string | null;
  created_at: Timestamp;
}
export interface GymProductsTable {
  id: Generated<string>;
  gym_id: string;
  name: string;
  category: Generated<"drinks" | "snacks" | "supplements" | "gear" | "services" | "other">;
  price: Num;
  cost: ColumnType<string, number | string | undefined, number | string>;
  stock: number | null;
  low_stock_at: Generated<number>;
  barcode: string | null;
  status: Generated<"active" | "archived">;
  created_at: Timestamp;
  updated_at: Timestamp;
}
export interface GymSalesTable {
  id: Generated<string>;
  gym_id: string;
  branch_id: string | null;
  member_id: string | null;
  total: Num;
  cost_total: ColumnType<string, number | string | undefined, number | string>;
  method: "cash" | "card" | "wallet" | "bank_transfer";
  sold_by: string | null;
  voided_at: Date | null;
  voided_by: string | null;
  void_reason: string | null;
  created_at: Timestamp;
}
export interface GymSaleItemsTable {
  sale_id: string;
  product_id: string | null;
  name: string;
  qty: number;
  unit_price: Num;
  unit_cost: ColumnType<string, number | string | undefined, number | string>;
}
export interface GymStockMovesTable {
  id: Generated<string>;
  gym_id: string;
  product_id: string;
  qty: number;
  reason: "sale" | "restock" | "count" | "void";
  sale_id: string | null;
  note: Generated<string>;
  created_by: string | null;
  created_at: Timestamp;
}
export interface GymDevicesTable {
  id: Generated<string>;
  gym_id: string;
  branch_id: string;
  name: string;
  key_hash: string;
  key_hint: string;
  status: Generated<"active" | "revoked">;
  last_seen_at: Date | null;
  created_by: string | null;
  created_at: Timestamp;
}
export interface FoodLogsTable {
  id: Generated<string>;
  user_id: string;
  client_id: string;
  logged_on: DateStr;
  meal: "breakfast" | "lunch" | "dinner" | "snack";
  name: string;
  food_id: string | null;
  grams: ColumnType<string | null, number | null | undefined, number | null>;
  calories: ColumnType<string, number, number>;
  protein_g: ColumnType<string, number | undefined, number>;
  carbs_g: ColumnType<string, number | undefined, number>;
  fat_g: ColumnType<string, number | undefined, number>;
  source: Generated<"list" | "ai" | "manual">;
  created_at: Timestamp;
}

export interface WaterLogsTable {
  user_id: string;
  logged_on: DateStr;
  ml: number;
  updated_at: Timestamp;
}

export interface ChallengesTable {
  id: Generated<string>;
  owner_kind: "coach" | "gym" | "corporate";
  coach_user_id: string | null;
  gym_id: string | null;
  corporate_id: ColumnType<string | null, string | null | undefined, string | null>;
  title: string;
  description: Generated<string>;
  metric: "workouts" | "volume_kg" | "minutes" | "check_ins" | "pass_visits";
  goal: ColumnType<string | null, number | null | undefined, number | null>;
  prize: Generated<string>;
  starts_on: DateStr;
  ends_on: DateStr;
  status: Generated<"active" | "cancelled">;
  created_by: string | null;
  created_at: Timestamp;
}

export interface ChallengeParticipantsTable {
  challenge_id: string;
  user_id: string;
  joined_at: Timestamp;
}

export interface BillingTiersTable {
  id: Generated<string>;
  name_en: string;
  name_ar: string;
  max_active_members: number | null;
  monthly_price: ColumnType<string, number | undefined, number>;
  status: Generated<"active" | "archived">;
  created_at: Timestamp;
}

export interface GymBillingTable {
  gym_id: string;
  trial_ends_on: DateStr;
  note: Generated<string>;
  updated_at: Timestamp;
}

export interface GymInvoicesTable {
  id: Generated<string>;
  gym_id: string;
  month: DateStr;
  active_members: number;
  tier_id: string | null;
  tier_name_en: string;
  tier_name_ar: string;
  amount: ColumnType<string, number, number>;
  due_on: DateStr;
  status: Generated<"due" | "paid" | "void">;
  paid_at: Date | null;
  method: "cash" | "bank_transfer" | "wallet" | "card" | "instapay" | null;
  reference: string | null;
  recorded_by: string | null;
  created_at: Timestamp;
}

export interface CorporateAccountsTable {
  id: Generated<string>;
  name: string;
  contact_name: Generated<string>;
  contact_phone: string | null;
  contact_email: string | null;
  status: Generated<"active" | "paused" | "ended">;
  created_by: string | null;
  created_at: Timestamp;
  updated_at: Timestamp;
}
export interface CorporateManagersTable {
  corporate_id: string;
  user_id: string;
  added_by: string | null;
  created_at: Timestamp;
}
export interface CorporateContractsTable {
  id: Generated<string>;
  corporate_id: string;
  pass_plan_id: string;
  seats: number;
  price_per_seat: ColumnType<string, number, number>;
  starts_on: DateStr;
  ends_on: DateStr;
  status: Generated<"active" | "cancelled">;
  note: Generated<string>;
  created_by: string | null;
  created_at: Timestamp;
  updated_at: Timestamp;
}
export interface CorporateEmployeesTable {
  id: Generated<string>;
  corporate_id: string;
  full_name: string;
  email: string | null;
  phone: string | null;
  user_id: string | null;
  status: Generated<"invited" | "active" | "declined" | "removed">;
  invited_by: string | null;
  joined_at: Date | null;
  removed_at: Date | null;
  created_at: Timestamp;
  updated_at: Timestamp;
}
export interface CorporateInvoicesTable {
  id: Generated<string>;
  contract_id: string;
  period_start: DateStr;
  period_end: DateStr;
  seats: number;
  amount: ColumnType<string, number, number>;
  due_on: DateStr;
  status: Generated<"due" | "paid" | "void">;
  paid_at: Date | null;
  method: "cash" | "bank_transfer" | "wallet" | "card" | "instapay" | null;
  reference: string | null;
  recorded_by: string | null;
  created_at: Timestamp;
}

export interface SimulationScenariosTable {
  id: Generated<string>;
  name: string;
  inputs: Json;
  created_by: string | null;
  created_at: Timestamp;
}

export interface FeaturedCoachesTable {
  id: Generated<string>;
  coach_user_id: string;
  starts_on: DateStr;
  ends_on: DateStr;
  amount: ColumnType<string, number | undefined, number>;
  note: Generated<string>;
  status: Generated<"active" | "ended">;
  created_by: string | null;
  created_at: Timestamp;
}

export interface RewardFlagReviewsTable {
  gym_id: string;
  flag_key: string;
  outcome: "ok" | "fraud";
  note: Generated<string>;
  reviewed_by: string | null;
  created_at: Timestamp;
}

export interface DB {
  reward_flag_reviews: RewardFlagReviewsTable;
  featured_coaches: FeaturedCoachesTable;
  pass_blackouts: PassBlackoutsTable;
  simulation_scenarios: SimulationScenariosTable;
  corporate_accounts: CorporateAccountsTable;
  corporate_managers: CorporateManagersTable;
  corporate_contracts: CorporateContractsTable;
  corporate_employees: CorporateEmployeesTable;
  corporate_invoices: CorporateInvoicesTable;
  billing_tiers: BillingTiersTable;
  gym_billing: GymBillingTable;
  gym_invoices: GymInvoicesTable;
  food_logs: FoodLogsTable;
  challenges: ChallengesTable;
  challenge_participants: ChallengeParticipantsTable;
  water_logs: WaterLogsTable;
  posts: PostsTable;
  post_likes: PostLikesTable;
  post_comments: PostCommentsTable;
  follows: FollowsTable;
  user_blocks: UserBlocksTable;
  content_reports: ContentReportsTable;
  sellers: SellersTable;
  products: ProductsTable;
  shop_orders: ShopOrdersTable;
  gym_pickup_points: GymPickupPointsTable;
  gym_coach_partners: GymCoachPartnersTable;
  gym_equipment: GymEquipmentTable;
  gym_reward_settings: GymRewardSettingsTable;
  gym_referrals: GymReferralsTable;
  gym_points: GymPointsTable;
  premium_periods: PremiumPeriodsTable;
  gym_pt_assessments: GymPtAssessmentsTable;
  shop_order_items: ShopOrderItemsTable;
  ai_requests: AiRequestsTable;
  ai_meal_plans: AiMealPlansTable;
  form_sessions: FormSessionsTable;
  coach_packages: CoachPackagesTable;
  orders: OrdersTable;
  payment_events: PaymentEventsTable;
  coach_subscriptions: CoachSubscriptionsTable;
  ledger_entries: LedgerEntriesTable;
  payouts: PayoutsTable;
  membership_plans: MembershipPlansTable;
  gym_members: GymMembersTable;
  memberships: MembershipsTable;
  membership_events: MembershipEventsTable;
  gym_payments: GymPaymentsTable;
  gym_offers: GymOffersTable;
  gym_receipt_counters: GymReceiptCountersTable;
  gym_expenses: GymExpensesTable;
  gym_cash_closes: GymCashClosesTable;
  gym_leads: GymLeadsTable;
  gym_contacts: GymContactsTable;
  gym_broadcasts: GymBroadcastsTable;
  gym_classes: GymClassesTable;
  gym_class_bookings: GymClassBookingsTable;
  gym_class_cancellations: GymClassCancellationsTable;
  gym_pt_packages: GymPtPackagesTable;
  gym_pt_subscriptions: GymPtSubscriptionsTable;
  gym_pt_sessions: GymPtSessionsTable;
  gym_staff_pay: GymStaffPayTable;
  gym_shifts: GymShiftsTable;
  gym_staff_attendance: GymStaffAttendanceTable;
  gym_payroll_adjustments: GymPayrollAdjustmentsTable;
  gym_payroll_payments: GymPayrollPaymentsTable;
  gym_products: GymProductsTable;
  gym_sales: GymSalesTable;
  gym_sale_items: GymSaleItemsTable;
  gym_stock_moves: GymStockMovesTable;
  gym_devices: GymDevicesTable;
  check_ins: CheckInsTable;
  notifications: NotificationsTable;
  coach_profiles: CoachProfilesTable;
  coach_certifications: CoachCertificationsTable;
  coach_clients: CoachClientsTable;
  coach_checkins: CoachCheckinsTable;
  coach_client_notes: CoachClientNotesTable;
  coach_client_payments: CoachClientPaymentsTable;
  coach_library_programs: CoachLibraryProgramsTable;
  coach_meal_plans: CoachMealPlansTable;
  coach_intakes: CoachIntakesTable;
  coach_discount_codes: CoachDiscountCodesTable;
  meal_plan_checks: MealPlanChecksTable;
  coach_library_meal_plans: CoachLibraryMealPlansTable;
  conversations: ConversationsTable;
  conversation_members: ConversationMembersTable;
  messages: MessagesTable;
  coach_habits: CoachHabitsTable;
  coach_reviews: CoachReviewsTable;
  coach_transformations: CoachTransformationsTable;
  habit_checks: HabitChecksTable;
  coach_automations: CoachAutomationsTable;
  coach_automation_sends: CoachAutomationSendsTable;
  exercises: ExercisesTable;
  workout_programs: WorkoutProgramsTable;
  workout_days: WorkoutDaysTable;
  workout_exercises: WorkoutExercisesTable;
  workout_sessions: WorkoutSessionsTable;
  workout_sets: WorkoutSetsTable;
  personal_records: PersonalRecordsTable;
  current_personal_records: PersonalRecordsTable;
  measurements: MeasurementsTable;
  pass_plans: PassPlansTable;
  pass_partners: PassPartnersTable;
  pass_subscriptions: PassSubscriptionsTable;
  pass_visits: PassVisitsTable;
  progress_photos: ProgressPhotosTable;
  users: UsersTable;
  profiles: ProfilesTable;
  gyms: GymsTable;
  gym_branches: GymBranchesTable;
  roles: RolesTable;
  permissions: PermissionsTable;
  role_permissions: RolePermissionsTable;
  user_roles: UserRolesTable;
  audit_logs: AuditLogsTable;
  feature_flags: FeatureFlagsTable;
  feature_flag_rules: FeatureFlagRulesTable;
  push_devices: PushDevicesTable;
}

export type User = Selectable<UsersTable>;
export type Profile = Selectable<ProfilesTable>;
export type Gym = Selectable<GymsTable>;
export type GymBranch = Selectable<GymBranchesTable>;
export type NewAuditLog = Insertable<AuditLogsTable>;
export type ProfileUpdate = Updateable<ProfilesTable>;
