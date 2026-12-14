import '../../features/workout/pose/exercise_specs.dart';
import '../services/meal_planner.dart';
import '../../features/workout/pose/rep_counter.dart';

/// Lightweight bilingual strings (Arabic first, English second).
class S {
  const S(this.lang);
  final String lang;
  bool get isAr => lang == 'ar';

  String _t(String ar, String en) => isAr ? ar : en;

  String get appName => 'GymMate';
  String get tagline => _t('كوتش شخصي في جيبك', 'Your personal coach in your pocket');
  String get email => _t('البريد الإلكتروني', 'Email');
  String get password => _t('كلمة المرور', 'Password');
  String get signIn => _t('تسجيل الدخول', 'Sign in');
  String get signUp => _t('إنشاء حساب', 'Create account');
  String get noAccount => _t('معندكش حساب؟ سجّل', "No account? Sign up");
  String get haveAccount => _t('عندك حساب؟ ادخل', 'Have an account? Sign in');
  String get forgotPassword => _t('نسيت كلمة المرور؟', 'Forgot password?');
  String get resetSent => _t('بعتنالك لينك على الإيميل', 'Reset link sent to your email');
  String get signOut => _t('تسجيل الخروج', 'Sign out');
  String get deleteAccount => _t('حذف الحساب', 'Delete account');
  String get privacyPolicy => _t('سياسة الخصوصية', 'Privacy policy');
  String get terms => _t('الشروط والأحكام', 'Terms of use');
  String get agreePrefix => _t('بإنشاء حساب انت موافق على', 'By creating an account you agree to the');
  String get and => _t('و', 'and');
  String get healthNotice => _t(
      'GymMate مش بديل عن الدكتور. استشير دكتور قبل أي برنامج تمارين أو نظام أكل.',
      'GymMate is not a substitute for a doctor. Consult one before starting any workout or diet program.');
  String get deleteAccountConfirm => _t('هيتم حذف حسابك وكل بياناتك نهائياً. متأكد؟', 'This permanently deletes your account and all data. Are you sure?');
  String get cancel => _t('إلغاء', 'Cancel');
  String get confirm => _t('تأكيد', 'Confirm');
  String get save => _t('حفظ', 'Save');
  String get next => _t('التالي', 'Next');

  String get setupTitle => _t('عرّفنا بيك', 'Tell us about you');
  String get name => _t('الاسم', 'Name');
  String get age => _t('السن', 'Age');
  String get height => _t('الطول (سم)', 'Height (cm)');
  String get weight => _t('الوزن (كجم)', 'Weight (kg)');
  String get sex => _t('النوع', 'Sex');
  String get male => _t('ذكر', 'Male');
  String get female => _t('أنثى', 'Female');
  String get goal => _t('الهدف', 'Goal');
  String get cut => _t('تخسيس', 'Cut');
  String get bulk => _t('تضخيم', 'Bulk');
  String get tone => _t('تونينج', 'Tone');
  String get level => _t('المستوى', 'Level');
  String get beginner => _t('مبتدئ', 'Beginner');
  String get intermediate => _t('متوسط', 'Intermediate');
  String get advanced => _t('متقدم', 'Advanced');
  String get activity => _t('النشاط اليومي', 'Daily activity');
  List<String> get activityLevels => isAr
      ? ['قليل جداً', 'خفيف', 'متوسط', 'عالي', 'عالي جداً']
      : ['Sedentary', 'Light', 'Moderate', 'Active', 'Very active'];
  String get language => _t('اللغة', 'Language');

  String get tabWorkouts => _t('التمارين', 'Workouts');
  String get tabNutrition => _t('التغذية', 'Nutrition');
  String get tabProgress => _t('التطور', 'Progress');
  String get tabProfile => _t('حسابي', 'Profile');

  String get readySplits => _t('سبليتات جاهزة', 'Ready-made splits');
  String daysPerWeek(int n) => _t('$n أيام في الأسبوع', '$n days / week');
  String setsReps(int s, String r) => _t('$s مجموعات × $r', '$s sets × $r');
  String get startWorkout => _t('ابدأ التمرين', 'Start workout');
  String get cameraTracked => _t('الكاميرا بتعد', 'Camera tracked');
  String get finishWorkout => _t('إنهاء التمرين', 'Finish workout');
  String get workoutSaved => _t('التمرين اتحفظ 💪', 'Workout saved 💪');
  String get reps => _t('عدات', 'Reps');
  String get weightKg => _t('الوزن', 'Weight');
  String get logSet => _t('سجّل المجموعة', 'Log set');
  String get useCamera => _t('عدّ بالكاميرا', 'Count with camera');
  String get formScore => _t('جودة الفورم', 'Form score');
  String get done => _t('تم', 'Done');
  String get cameraPermission => _t('محتاجين إذن الكاميرا عشان نعد العدات ونصحح الفورم', 'Camera access is needed to count reps and check form');
  String get positionHint => _t('خلي جسمك كله باين في الكادر', 'Keep your whole body in frame');

  String get dailyTargets => _t('احتياجك اليومي', 'Daily targets');
  String get calories => _t('سعرات', 'Calories');
  String get protein => _t('بروتين', 'Protein');
  String get carbs => _t('كارب', 'Carbs');
  String get fat => _t('دهون', 'Fat');
  String get generateMealPlan => _t('اعمللي خطة أكل بالذكاء الاصطناعي', 'Generate AI meal plan');
  String get generating => _t('بنجهز خطتك...', 'Building your plan...');
  String get mealPlanError => _t('حصلت مشكلة، جرب تاني', 'Something went wrong, try again');
  String get nutritionDisclaimer => _t('الأرقام تقديرية ومش بديل عن استشارة أخصائي تغذية.', 'Estimates only, not a substitute for advice from a dietitian.');

  String get noSessions => _t('لسه مفيش تمارين متسجلة', 'No workouts logged yet');
  String get weeklyVolume => _t('الحجم التدريبي (كجم)', 'Training volume (kg)');
  String get totalWorkouts => _t('عدد التمارين', 'Workouts');
  String get totalReps => _t('إجمالي العدات', 'Total reps');
  String get recentSessions => _t('آخر التمارين', 'Recent sessions');
  String minutes(int m) => _t('$m دقيقة', '$m min');

  // Voice coaching
  String repSpoken(int n) => isAr ? '$n' : '$n';
  String get goodRep => _t('ممتاز', 'Good');
  String issue(FormIssue i) => switch (i) {
        FormIssue.notDeepEnough => _t('انزل أكتر', 'Go deeper'),
        FormIssue.kneesCaving => _t('افتح ركبك لبرا', 'Push your knees out'),
        FormIssue.backLeaning => _t('ظهرك مفرود', 'Keep your back straight'),
        FormIssue.hipsSagging => _t('شد بطنك وارفع وسطك', 'Brace your core, hips up'),
        FormIssue.elbowsFlaring => _t('قفل كوعك جنبك', 'Tuck your elbows'),
        FormIssue.swinging => _t('ثبت كوعك ومتمرجحش', "Keep elbows still, don't swing"),
        FormIssue.partialLockout => _t('افرد دراعك للآخر', 'Lock out fully'),
        FormIssue.armsUneven => _t('حرّك دراعاتك مع بعض', 'Keep arms moving together'),
        FormIssue.elbowsAwayFromBody => _t('خلي كوعك لازق في جسمك', 'Keep elbows close to your body'),
        FormIssue.elbowsNotUnderShoulders => _t('كوعك يبقى تحت كتفك', 'Keep elbows in line with shoulders'),
        FormIssue.raisingTooHigh => _t('متطلعش أعلى من كتفك', "Don't raise above shoulder level"),
        FormIssue.elbowsTooNarrow => _t('وسّع كوعك شوية', 'Keep elbows wider apart'),
        FormIssue.hipMoving => _t('ثبت وسطك، حرك رجلك بس', 'Keep hips still, move only the leg'),
        FormIssue.extendFully => _t('افرد رجلك للآخر', 'Extend your leg fully'),
        FormIssue.neckPulling => _t('متشدش من رقبتك، استخدم بطنك', "Don't pull with your neck, use your abs"),
        FormIssue.armsNotShoulderHeight => _t('خلي دراعك في مستوى كتفك', 'Keep arms at shoulder height'),
        FormIssue.shrugHigher => _t('ارفع كتفك أكتر', 'Raise your shoulders higher'),
      };

  String viewHint(CameraView v) => switch (v) {
        CameraView.front => _t('قف في وش الكاميرا وخلي جسمك كله باين', 'Face the camera, whole body in frame'),
        CameraView.side => _t('قف بجنبك للكاميرا وخلي جسمك كله باين', 'Stand sideways to the camera, whole body in frame'),
      };

  // ---- Gym app ----
  String get gymDashboard => _t('إدارة الجيم', 'Gym dashboard');
  String get gymDashboardSub => _t('لأصحاب الجيمات: أعضاء، حضور، اشتراكات وإيرادات', 'For gym owners: members, attendance, subscriptions, revenue');
  String get myGym => _t('اشتراكي في الجيم', 'My gym membership');
  String get createGym => _t('سجّل جيمك', 'Register your gym');
  String get addBranch => _t('إضافة فرع', 'Add branch');
  String get staff => _t('الموظفين', 'Staff');
  String get staffCode => _t('كود الموظفين', 'Staff code');
  String get staffCodeHelp => _t(
      'الموظف (الريسيبشن) يفتح لوحة الجيم ويدوس "انضم كموظف" ويكتب الكود ده. يقدر يضيف أعضاء ويجدد ويسجل الدخول، لكن مش هيشوف الإيرادات.',
      'Your receptionist opens the gym dashboard, taps "Join as staff" and enters this code. Staff can add members, renew and scan entries, but cannot see revenue.');
  String get newCode => _t('كود جديد', 'New code');
  String get noStaff => _t('مفيش موظفين لسه', 'No staff yet');
  String get joinAsStaff => _t('انضم كموظف في جيم', 'Join a gym as staff');
  String get joinedAsStaff => _t('تمام، انت دلوقتي موظف في الجيم', 'Done, you are now staff at this gym');
  String get remove => _t('إزالة', 'Remove');
  String get gymName => _t('اسم الجيم / الفرع', 'Gym / branch name');
  String get city => _t('المدينة', 'City');
  String get create => _t('إنشاء', 'Create');
  String get tabDashboard => _t('الرئيسية', 'Dashboard');
  String get tabMembers => _t('الأعضاء', 'Members');
  String get tabScan => _t('مسح QR', 'Scan QR');
  String get tabPlans => _t('الباقات', 'Plans');
  String get activeMembers => _t('أعضاء نشطين', 'Active members');
  String get expiringSoon => _t('هينتهي قريب', 'Expiring soon');
  String get expired => _t('منتهي', 'Expired');
  String get active => _t('نشط', 'Active');
  String get revenueToday => _t('إيراد النهارده', 'Revenue today');
  String get revenueMonth => _t('إيراد الشهر', 'Revenue this month');
  String get checkInsToday => _t('حضور النهارده', 'Check-ins today');
  String get monthlyRevenue => _t('الإيرادات الشهرية', 'Monthly revenue');
  String get atRisk => _t('أعضاء مبطلين (ممكن يسيبوا)', "Members who stopped coming");
  String daysAgo(int d) => _t('من $d يوم', '$d days ago');
  String get neverVisited => _t('لسه مجاش', 'Never visited');
  String get addMember => _t('إضافة عضو', 'Add member');
  String get phone => _t('رقم الموبايل', 'Phone');
  String get plan => _t('الباقة', 'Plan');
  String get noPlans => _t('ضيف باقة الأول من تاب الباقات', 'Add a plan first in the Plans tab');
  String get addPlan => _t('إضافة باقة', 'Add plan');
  String get planName => _t('اسم الباقة', 'Plan name');
  String get durationDays => _t('المدة (أيام)', 'Duration (days)');
  String get price => _t('السعر', 'Price');
  String get renew => _t('تجديد', 'Renew');
  String get renewed => _t('تم التجديد', 'Renewed');
  String get delete => _t('حذف', 'Delete');
  String get search => _t('بحث', 'Search');
  String get all => _t('الكل', 'All');
  String endsOn(String d) => _t('ينتهي $d', 'Ends $d');
  String get attendance => _t('سجل الحضور', 'Attendance');
  String visits(int n) => _t('$n زيارة', '$n visits');
  String get memberQr => _t('كود الدخول', 'Entry QR code');
  String get joinCode => _t('كود الربط بالتطبيق', 'App join code');
  String get joinCodeHelp => _t('العضو يكتب الكود ده في التطبيق عشان الـ QR يظهر على موبايله ويوصله تنبيه التجديد', 'The member enters this code in the app to get their QR on their phone and renewal alerts');
  String get copied => _t('اتنسخ', 'Copied');
  String get checkInOk => _t('أهلاً! تم تسجيل الحضور', 'Welcome! Checked in');
  String get checkInAlready => _t('اتسجل حضوره النهارده بالفعل', 'Already checked in today');
  String get checkInExpired => _t('الاشتراك منتهي — محتاج تجديد', 'Subscription expired — renewal needed');
  String get checkInInvalid => _t('كود غير صالح', 'Invalid code');
  String get pointCamera => _t('وجّه الكاميرا على كود العضو', "Point the camera at the member's code");
  String get joinGym => _t('اربط اشتراكك', 'Link your membership');
  String get enterJoinCode => _t('اكتب الكود اللي الجيم اداهولك', 'Enter the code your gym gave you');
  String get join => _t('ربط', 'Link');
  String get noMemberships => _t('مفيش اشتراك مربوط لسه', 'No linked membership yet');
  String get showAtEntrance => _t('وري الكود ده عند الدخول', 'Show this code at the entrance');
  String get joinFailed => _t('الكود مش صحيح أو مستخدم قبل كده', 'Code is invalid or already used');

  // ---- Coach app ----
  String get coaches => _t('الكوتشات', 'Coaches');
  String get findCoach => _t('اختار كوتش يتابعك', 'Find a coach');
  String get noCoaches => _t('مفيش كوتشات متاحين دلوقتي', 'No coaches available yet');
  String yearsExp(int y) => _t('خبرة $y سنين', '$y yrs experience');
  String reviewsCount(int n) => _t('$n تقييم', '$n reviews');
  String get packages => _t('الباقات', 'Packages');
  String get reviews => _t('التقييمات', 'Reviews');
  String get subscribe => _t('اشترك', 'Subscribe');
  String get monthly => _t('شهري', 'Monthly');
  String get quarterly => _t('٣ شهور', '3 months');
  String get session => _t('سيشن منفردة', 'Single session');
  String get openingPayment => _t('بنفتح صفحة الدفع...', 'Opening payment page...');
  String get paymentPending => _t('مستني تأكيد الدفع', 'Waiting for payment confirmation');
  String get paymentFailed => _t('معرفناش نبدأ الدفع، جرب تاني', 'Could not start payment, try again');
  String get subscribed => _t('مشترك', 'Subscribed');
  String get myCoach => _t('الكوتش بتاعي', 'My coach');
  String get chat => _t('دردشة', 'Chat');
  String get typeMessage => _t('اكتب رسالة...', 'Type a message...');
  String get rateCoach => _t('قيّم الكوتش', 'Rate your coach');
  String get writeReview => _t('اكتب رأيك (اختياري)', 'Write a review (optional)');
  String get coachDashboard => _t('لوحة الكوتش', 'Coach dashboard');
  String get coachDashboardSub => _t('للكوتشات: بروفايل، باقات، عملاء، دردشة وأرباح', 'For coaches: profile, packages, clients, chat, earnings');
  String get tabClients => _t('العملاء', 'Clients');
  String get tabReports => _t('التقارير', 'Reports');
  String get tabMyProfile => _t('البروفايل', 'Profile');
  String get displayName => _t('الاسم اللي هيظهر', 'Display name');
  String get bio => _t('نبذة عنك', 'About you');
  String get specialties => _t('التخصصات (افصل بفاصلة)', 'Specialties (comma separated)');
  String get experienceYears => _t('سنين الخبرة', 'Years of experience');
  String get publishProfile => _t('اظهر للمتمرنين', 'Visible to trainees');
  String get packageType => _t('نوع الباقة', 'Package type');
  String get description => _t('الوصف', 'Description');
  String get activePackage => _t('متاحة للبيع', 'Available for sale');
  String get noClients => _t('لسه مفيش عملاء', 'No clients yet');
  String get earningsMonth => _t('أرباح الشهر', 'Earnings this month');
  String get totalEarnings => _t('إجمالي الأرباح', 'Total earnings');
  String get rating => _t('التقييم', 'Rating');
  String get monthlyEarnings => _t('الأرباح الشهرية', 'Monthly earnings');
  String get bestSelling => _t('الأكثر مبيعاً', 'Best-selling packages');
  String commissionNote(int pct) => _t('التطبيق بياخد $pct٪ عمولة من كل اشتراك، والباقي ليك.', 'The app keeps a $pct% commission on each subscription; the rest is yours.');
  String get clientProgress => _t('تطور العميل', 'Client progress');
  String get lastWorkout => _t('آخر تمرين', 'Last workout');

  // ---- Weekly meal planner ----
  String get weeklyPlan => _t('خطة الأكل الأسبوعية', 'Weekly meal plan');
  String get newPlan => _t('خطة جديدة', 'New plan');
  String get aiPlanOptional => _t('أو جرب خطة بالذكاء الاصطناعي', 'Or try an AI-written plan');
  String mealName(MealType t) => switch (t) {
        MealType.breakfast => _t('الفطار', 'Breakfast'),
        MealType.lunch => _t('الغدا', 'Lunch'),
        MealType.snack => _t('سناك', 'Snack'),
        MealType.dinner => _t('العشا', 'Dinner'),
      };
  String get dayTotal => _t('إجمالي اليوم', 'Day total');
  String macroSplit(int p, int c, int f) => _t('بروتين $p٪ · كارب $c٪ · دهون $f٪', 'Protein $p% · Carbs $c% · Fat $f%');
  String get grams => _t('جم', 'g');
}
