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
    blurb: "Free manual logging for every family, with no plan attached.",
    items: [
      "Log sleep, feeds, diapers and stirs",
      "Full history and the Today timeline",
      "Sync with up to 6 caregivers",
      "Yours forever, no trial",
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
    blurb: "For people who already pay for an OpenRouter key.",
    items: [
      "Everything in Free",
      "AI planning and chat on your key",
      "Pick the model and reasoning level",
      "Your key, your usage costs",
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
    blurb: "Fast, reliable everyday planning and chat.",
    items: [
      "Everything in Free",
      "AI plans, chat and questions",
      "Lull picks and upgrades the AI",
      "No account or key to set up",
    ],
    ctaLabel: "Try 7 days free",
  },
  {
    id: "pro",
    name: "Pro",
    monthlyPrice: 24.99,
    annualPrice: 239.99,
    hasTrial: false,
    blurb: "Deeper reasoning for tough nights, transitions and chat.",
    items: [
      "Everything in Standard",
      "Deeper thinking on the morning plan",
      "Deeper answers in chat",
      "Best for regressions and big changes",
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
    const baseNote = annual
      ? `About $${monthlyEquivalent}/mo billed yearly (vs. $${tier.monthlyPrice.toFixed(2)}/mo) · Save ${savePercent}%.`
      : `Or $${tier.annualPrice.toFixed(2)}/yr · Save ${savePercent}%.`;
    const trialSuffix = tier.hasTrial ? " 7-day free trial." : " No free trial — upgrade anytime.";

    return {
      ...tier,
      price,
      per,
      savePercent,
      note: `${baseNote}${trialSuffix}`,
    };
  });
}
