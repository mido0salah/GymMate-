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
      };
}
