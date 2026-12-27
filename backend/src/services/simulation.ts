import { z } from "zod";

// A what-if model for GymMate's management: monthly numbers from a set of
// assumptions. Nothing here is a forecast; every input is the admin's own.

const Rate = z.number().min(0).max(1);
const Money = z.number().min(0).max(10_000_000);

export const SimulationIn = z.object({
  gyms: z.number().int().min(0).max(100_000),
  membersPerGym: z.number().int().min(0).max(100_000),
  activationRate: Rate.describe("Share of gym members who use the app"),
  saasPricePerGym: Money.describe("Monthly GymMate subscription per gym"),
  premiumConversion: Rate.describe("Share of active members on Premium"),
  premiumPrice: Money,
  coachingConversion: Rate.describe("Share of active members buying online coaching in a month"),
  avgCoachingValue: Money,
  coachCommission: Rate,
  coachGymShare: Rate.describe("Referring gym's share of coaching sales, paid out of GymMate's commission"),
  coachReferredShare: Rate.describe("Share of coaching sales that come through a gym"),
  marketplaceBuyerRate: Rate.describe("Share of active members ordering supplements in a month"),
  avgOrderValue: Money,
  shopCommission: Rate,
  pickupShare: Rate.describe("Pickup gym's share of goods, paid out of GymMate's commission"),
  pickupRate: Rate.describe("Share of orders picked up at a gym"),
  passSubscribers: z.number().int().min(0).max(10_000_000),
  passPrice: Money,
  passVisitsPerSubscriber: z.number().min(0).max(31),
  passPayoutPerVisit: Money,
  aiCostPerActiveMember: Money.describe("Monthly AI cost per active member"),
  paymentFeeRate: Rate.describe("Payment provider fee on online payments"),
  supportCostPerGym: Money,
  infraCostMonthly: Money,
});
export type SimulationInput = z.infer<typeof SimulationIn>;

const r2 = (n: number) => Math.round(n * 100) / 100;

/** Monthly results. GMV is what customers pay; revenue is what GymMate keeps. */
export function simulate(i: SimulationInput) {
  const totalMembers = i.gyms * i.membersPerGym;
  const activeMembers = totalMembers * i.activationRate;

  const saas = i.gyms * i.saasPricePerGym;
  const premium = activeMembers * i.premiumConversion * i.premiumPrice;

  const coachingGmv = activeMembers * i.coachingConversion * i.avgCoachingValue;
  // The gym's cut can't be more than GymMate's own commission.
  const coachGym = coachingGmv * i.coachReferredShare * Math.min(i.coachGymShare, i.coachCommission);
  const coaching = coachingGmv * i.coachCommission - coachGym;

  const shopGmv = activeMembers * i.marketplaceBuyerRate * i.avgOrderValue;
  const pickupGym = shopGmv * i.pickupRate * Math.min(i.pickupShare, i.shopCommission);
  const shop = shopGmv * i.shopCommission - pickupGym;

  const passGmv = i.passSubscribers * i.passPrice;
  const passGym = i.passSubscribers * i.passVisitsPerSubscriber * i.passPayoutPerVisit;
  const pass = passGmv - passGym;

  const gmv = saas + premium + coachingGmv + shopGmv + passGmv;
  const revenue = saas + premium + coaching + shop + pass;
  // Gym subscriptions are invoiced and paid by transfer, so no card fees on them.
  const paymentFees = (premium + coachingGmv + shopGmv + passGmv) * i.paymentFeeRate;
  const aiCost = activeMembers * i.aiCostPerActiveMember;
  const supportCost = i.gyms * i.supportCostPerGym;
  const grossProfit = revenue - paymentFees - aiCost - i.infraCostMonthly;
  const contribution = grossProfit - supportCost;
  const gymEarnings = coachGym + pickupGym + passGym;
  const pct = (n: number) => (revenue > 0 ? Math.round((n / revenue) * 1000) / 10 : null);

  return {
    totalMembers: Math.round(totalMembers),
    activeMembers: Math.round(activeMembers),
    gmv: r2(gmv),
    revenue: r2(revenue),
    revenueBySource: { saas: r2(saas), premium: r2(premium), coaching: r2(coaching), marketplace: r2(shop), pass: r2(pass) },
    gmvBySource: { saas: r2(saas), premium: r2(premium), coaching: r2(coachingGmv), marketplace: r2(shopGmv), pass: r2(passGmv) },
    costs: { paymentFees: r2(paymentFees), ai: r2(aiCost), support: r2(supportCost), infrastructure: r2(i.infraCostMonthly) },
    partners: {
      gymsTotal: r2(gymEarnings),
      perGym: i.gyms > 0 ? r2(gymEarnings / i.gyms) : 0,
      coachReferrals: r2(coachGym), pickups: r2(pickupGym), passVisits: r2(passGym),
      coachesNet: r2(coachingGmv * (1 - i.coachCommission)), merchantsNet: r2(shopGmv * (1 - i.shopCommission)),
    },
    grossProfit: r2(grossProfit),
    grossMarginPct: pct(grossProfit),
    contribution: r2(contribution),
    contributionMarginPct: pct(contribution),
    revenuePerActiveMember: activeMembers > 0 ? r2(revenue / activeMembers) : 0,
    annualRevenue: r2(revenue * 12),
  };
}
