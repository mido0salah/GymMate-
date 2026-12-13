/// Foods for the offline meal planner. All values are per 100 g of the food
/// as eaten (cooked for meat, fish, rice, pasta and legumes; dry for oats,
/// nuts and dates). Sources: USDA FoodData Central and Egyptian food
/// composition tables; rounded.
enum FoodCategory { eggsDairy, grains, fruits, leanMeat, fish, legumes, vegetables, nutsSeeds, snacks, fats }

class Food {
  const Food(this.id, this.nameEn, this.nameAr, this.category, this.protein, this.carbs, this.fat,
      {this.minG = 50, this.maxG = 300, this.step = 10});

  final String id;
  final String nameEn;
  final String nameAr;
  final FoodCategory category;
  final double protein;
  final double carbs;
  final double fat;

  /// Sensible portion bounds in grams.
  final double minG;
  final double maxG;
  final double step;

  double get kcal => protein * 4 + carbs * 4 + fat * 9;
  /// Share of this food's calories from each macro.
  double get proteinRatio => kcal == 0 ? 0 : protein * 4 / kcal;
  double get carbsRatio => kcal == 0 ? 0 : carbs * 4 / kcal;
  double get fatRatio => kcal == 0 ? 0 : fat * 9 / kcal;

  String name(String lang) => lang == 'ar' ? nameAr : nameEn;
}

const foods = <Food>[
  // Eggs & dairy
  Food('eggs', 'Eggs', 'بيض', FoodCategory.eggsDairy, 13, 1.1, 11, minG: 50, maxG: 200, step: 50),
  Food('egg_whites', 'Egg whites', 'بياض بيض', FoodCategory.eggsDairy, 11, 0.7, 0.2, minG: 66, maxG: 200, step: 33),
  Food('greek_yogurt', 'Greek yogurt (low-fat)', 'زبادي يوناني لايت', FoodCategory.eggsDairy, 10, 3.6, 0.4, minG: 100, maxG: 300),
  Food('cottage', 'Cottage cheese (areesh)', 'جبنة قريش', FoodCategory.eggsDairy, 11, 3.4, 4.3, minG: 50, maxG: 200),
  Food('milk', 'Low-fat milk', 'لبن خالي الدسم', FoodCategory.eggsDairy, 3.4, 5, 1, minG: 200, maxG: 300, step: 50),
  // Grains & starches
  Food('oats', 'Oats (dry)', 'شوفان', FoodCategory.grains, 13, 66, 7, minG: 30, maxG: 100),
  Food('baladi_bread', 'Baladi bread', 'عيش بلدي', FoodCategory.grains, 9, 55, 1.5, minG: 45, maxG: 180, step: 45),
  Food('brown_rice', 'Brown rice (cooked)', 'رز بني', FoodCategory.grains, 2.6, 23, 0.9, minG: 100, maxG: 450),
  Food('white_rice', 'White rice (cooked)', 'رز أبيض', FoodCategory.grains, 2.7, 28, 0.3, minG: 100, maxG: 450),
  Food('pasta', 'Pasta (cooked)', 'مكرونة', FoodCategory.grains, 5.8, 31, 0.9, minG: 100, maxG: 450),
  Food('sweet_potato', 'Sweet potato (baked)', 'بطاطا', FoodCategory.grains, 2, 21, 0.2, minG: 100, maxG: 450),
  Food('potato', 'Potato (boiled)', 'بطاطس مسلوقة', FoodCategory.grains, 2, 20, 0.1, minG: 100, maxG: 450),
  Food('rice_cakes', 'Rice cakes', 'رايس كيك', FoodCategory.snacks, 8, 81, 3, minG: 20, maxG: 50),
  // Fruits
  Food('banana', 'Banana', 'موز', FoodCategory.fruits, 1.1, 23, 0.3, minG: 100, maxG: 240, step: 20),
  Food('apple', 'Apple', 'تفاح', FoodCategory.fruits, 0.3, 14, 0.2, minG: 150, maxG: 300),
  Food('orange', 'Orange', 'برتقال', FoodCategory.fruits, 0.9, 12, 0.1, minG: 150, maxG: 300),
  Food('guava', 'Guava', 'جوافة', FoodCategory.fruits, 2.6, 14, 1, minG: 100, maxG: 250),
  Food('dates', 'Dates', 'بلح', FoodCategory.fruits, 2.5, 75, 0.4, minG: 20, maxG: 60),
  Food('berries', 'Mixed berries', 'توت', FoodCategory.fruits, 0.7, 14, 0.3, minG: 100, maxG: 200),
  // Lean meat
  Food('chicken_breast', 'Chicken breast (grilled)', 'صدور فراخ مشوية', FoodCategory.leanMeat, 31, 0, 3.6, minG: 100, maxG: 300),
  Food('turkey', 'Turkey breast', 'صدور رومي', FoodCategory.leanMeat, 29, 0, 1, minG: 100, maxG: 250),
  Food('lean_beef', 'Lean beef (cooked)', 'لحمة حمرا قليلة الدهن', FoodCategory.leanMeat, 26, 0, 8, minG: 100, maxG: 250),
  Food('beef_liver', 'Beef liver (grilled)', 'كبدة', FoodCategory.leanMeat, 29, 5, 5, minG: 100, maxG: 200),
  // Fish
  Food('tuna', 'Tuna (in water)', 'تونة مصفاة', FoodCategory.fish, 26, 0, 1, minG: 80, maxG: 240, step: 40),
  Food('tilapia', 'Tilapia (grilled)', 'سمك بلطي مشوي', FoodCategory.fish, 26, 0, 2.7, minG: 100, maxG: 300),
  Food('salmon', 'Salmon', 'سلمون', FoodCategory.fish, 25, 0, 13, minG: 100, maxG: 200),
  Food('shrimp', 'Shrimp (cooked)', 'جمبري', FoodCategory.fish, 24, 0.2, 0.3, minG: 100, maxG: 250),
  Food('sardines', 'Sardines (canned)', 'سردين', FoodCategory.fish, 25, 0, 11, minG: 80, maxG: 160),
  // Legumes
  Food('foul', 'Foul medames', 'فول مدمس', FoodCategory.legumes, 7.6, 18.7, 0.6, minG: 100, maxG: 300),
  Food('lentils', 'Lentils (cooked)', 'عدس', FoodCategory.legumes, 9, 20, 0.4, minG: 100, maxG: 300),
  Food('chickpeas', 'Chickpeas (cooked)', 'حمص', FoodCategory.legumes, 8.9, 27, 2.6, minG: 100, maxG: 250),
  Food('hummus', 'Hummus', 'حمص بالطحينة', FoodCategory.legumes, 8, 14, 10, minG: 30, maxG: 100),
  // Vegetables
  Food('salad', 'Green salad', 'سلطة خضرا', FoodCategory.vegetables, 1, 4, 0.2, minG: 100, maxG: 300),
  Food('broccoli', 'Broccoli', 'بروكلي', FoodCategory.vegetables, 2.8, 7, 0.4, minG: 100, maxG: 250),
  Food('spinach', 'Spinach', 'سبانخ', FoodCategory.vegetables, 2.9, 3.6, 0.4, minG: 100, maxG: 250),
  Food('zucchini', 'Zucchini', 'كوسة', FoodCategory.vegetables, 1.2, 3.1, 0.3, minG: 100, maxG: 300),
  Food('green_beans', 'Green beans', 'فاصوليا خضرا', FoodCategory.vegetables, 1.8, 7, 0.2, minG: 100, maxG: 250),
  Food('molokhia', 'Molokhia', 'ملوخية', FoodCategory.vegetables, 3, 6, 0.5, minG: 150, maxG: 300),
  Food('carrots', 'Carrots', 'جزر', FoodCategory.vegetables, 0.9, 10, 0.2, minG: 80, maxG: 200),
  // Nuts & seeds
  Food('almonds', 'Almonds', 'لوز', FoodCategory.nutsSeeds, 21, 22, 49, minG: 15, maxG: 40, step: 5),
  Food('walnuts', 'Walnuts', 'عين جمل', FoodCategory.nutsSeeds, 15, 14, 65, minG: 15, maxG: 30, step: 5),
  Food('peanuts', 'Peanuts', 'سوداني', FoodCategory.nutsSeeds, 26, 16, 49, minG: 15, maxG: 40, step: 5),
  Food('peanut_butter', 'Peanut butter', 'زبدة فول سوداني', FoodCategory.nutsSeeds, 25, 20, 50, minG: 15, maxG: 32, step: 16),
  // Cooking fat (added by the planner to lunch and dinner)
  Food('olive_oil', 'Olive oil (for cooking/salad)', 'زيت زيتون (للطبخ أو السلطة)', FoodCategory.fats, 0, 0, 100, minG: 5, maxG: 25, step: 5),
  // Snacks
  Food('whey', 'Whey protein', 'واي بروتين', FoodCategory.snacks, 80, 8, 6, minG: 30, maxG: 60, step: 30),
  Food('protein_bar', 'Protein bar', 'بروتين بار', FoodCategory.snacks, 30, 40, 15, minG: 50, maxG: 60, step: 10),
];
