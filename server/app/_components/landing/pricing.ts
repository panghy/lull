export type BillingPeriod = "annual" | "monthly";

export interface PricingTierDefinition {
  id: "free" | "byok" | "standard" | "pro";
  name: string;
  tag?: string;
  monthlyPrice: number;
  annualPrice: number;
  hasTrial: boolean;
  recommended?: boolean;
  blurb: string;
  items: readonly string[];
  ctaLabel: string;
}

export interface ComputedPricingCard extends PricingTierDefinition {
  price: string;
  per: string;
  savePercent: number;
  note: string;
}

export const PRICING_TIERS: readonly PricingTierDefinition[] = [
  {
    id: "free",
    name: "Free",
    monthlyPrice: 0,
    annualPrice: 0,
    hasTrial: false,
    blurb: "Manual logging, free forever.",
    items: [
      "Sleep, feeds, diapers & stirs",
      "Full history & Today timeline",
      "Sync up to 6 caregivers",
    ],
    ctaLabel: "Download free",
  },
  {
    id: "byok",
    name: "Your own key",
    tag: "(BYOK)",
    monthlyPrice: 1.99,
    annualPrice: 19.99,
    hasTrial: true,
    blurb: "Bring your own OpenRouter key.",
    items: [
      "Everything in Free",
      "AI planning & chat on your key",
      "Pick model & reasoning level",
    ],
    ctaLabel: "Try 7 days free",
  },
  {
    id: "standard",
    name: "Standard",
    monthlyPrice: 12.99,
    annualPrice: 119.99,
    hasTrial: true,
    recommended: true,
    blurb: "Fast everyday planning and chat.",
    items: [
      "Everything in Free",
      "Adaptive plans, chat & questions",
      "Auto-upgraded AI, zero setup",
    ],
    ctaLabel: "Try 7 days free",
  },
  {
    id: "pro",
    name: "Pro",
    monthlyPrice: 24.99,
    annualPrice: 239.99,
    hasTrial: false,
    blurb: "Deeper reasoning for tough nights.",
    items: [
      "Everything in Standard",
      "Deeper morning plan & chat",
      "Built for regressions & transitions",
    ],
    ctaLabel: "Go Pro",
  },
] as const;

export function calculateAnnualSavingsPercent(monthlyPrice: number, annualPrice: number): number {
  if (monthlyPrice <= 0) return 0;
  return Math.round((1 - annualPrice / (monthlyPrice * 12)) * 100);
}

export function getPricingCards(period: BillingPeriod): ComputedPricingCard[] {
  const annual = period === "annual";
  return PRICING_TIERS.map((tier) => {
    if (tier.monthlyPrice === 0) {
      return {
        ...tier,
        price: "$0",
        per: "forever",
        savePercent: 0,
        note: "No subscription needed.",
      };
    }

    const savePercent = calculateAnnualSavingsPercent(tier.monthlyPrice, tier.annualPrice);
    const price = annual ? `$${tier.annualPrice.toFixed(2)}` : `$${tier.monthlyPrice.toFixed(2)}`;
    const per = annual ? "a year" : "a month";
    const monthlyEquivalent = (tier.annualPrice / 12).toFixed(2);
    const note = annual
      ? `About $${monthlyEquivalent}/mo yearly (vs. $${tier.monthlyPrice.toFixed(2)}/mo) · Save ${savePercent}%.${
          tier.hasTrial ? " 7-day free trial." : " No free trial."
        }`
      : `Or $${tier.annualPrice.toFixed(2)}/yr (save ${savePercent}%)${
          tier.hasTrial ? " · 7-day free trial." : "."
        }`;

    return {
      ...tier,
      price,
      per,
      savePercent,
      note,
    };
  });
}
