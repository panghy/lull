# App Store Review Notes — Lull

## Business Model & Subscriptions

Lull is free to download and includes **free manual logging, full history, Today timeline, caregiver sync, and adding/editing babies** forever without a subscription.

AI sleep planning, proactive nudges, and Ask Lull chat are unlocked by a single family-wide App Store Subscription Group (**Lull Family**, **Apple Family Sharing = OFF** because one Lull subscription already covers up to 6 invited caregivers inside the family via QR code):

- **Lull Standard** (`baby.lull.sub.standard.monthly` $12.99/mo, `baby.lull.sub.standard.annual` $119.99/yr — 7-day free trial): managed everyday AI planning & chat; Lull selects and upgrades the underlying models.
- **Lull Pro** (`baby.lull.sub.pro.monthly` $24.99/mo, `baby.lull.sub.pro.annual` $239.99/yr — no free trial): deeper reasoning for tough nights, transitions, and chat.
- **Lull BYOK** (`baby.lull.sub.byok.monthly` $1.99/mo, `baby.lull.sub.byok.annual` $19.99/yr — 7-day free trial): advanced tier for existing OpenRouter API users who prefer to connect their own OpenRouter key.

## BYOK & Guideline 3.1.1 Posture

- BYOK is an **Apple In-App Purchase subscription** inside the same Subscription Group (covering Lull's ongoing backend sync, database, and push infrastructure).
- There are **zero** external signup, purchase, or credit top-up links anywhere in the app (`KeyCard.swift` and `SettingsView.swift` contain no links to `openrouter.ai`).
- Standard and Pro users never see OpenRouter UI, API key fields, or model pickers.
- For BYOK users, the optional **"Connect with OpenRouter"** button uses `ASWebAuthenticationSession` (OAuth PKCE) solely to authenticate an existing OpenRouter account and issue a scoped API key directly to Lull's server (`PUT /api/settings/key`), or users may paste an existing key directly.
- If the review team wishes to test the BYOK tier end-to-end, please use the capped test OpenRouter API key provided in App Store Connect's Review Information notes field (never committed to this public repository).

## Testing Instructions

1. **Free manual logging:** Sign in with Apple → enter a baby profile → tap **"Continue free (manual logging)"** on the Plan Picker → lands directly on Home with sleep/feed/diaper logging, history, and Settings → Add baby working with zero AI calls or subscription required.
2. **Managed Standard / Pro:** Sign in with Apple → enter a baby profile → select **Standard** (7-day free trial in StoreKit Sandbox) or **Pro** → completes onboarding questions, today backfill, first plan, and notifications with zero OpenRouter UI.
3. **Subscription management & Restore:** Open **Settings → Subscription** to verify current tier, Apple's native Manage Subscriptions sheet, and **Restore Purchases**.

## Non-Medical-Advice Disclosure & Legal URLs

- Non-medical-advice disclosure is displayed during onboarding (Baby & Plan Picker steps), in **Settings → About**, and in the App Store description.
- Privacy Policy: `https://lull.family/privacy`
- Terms of Use: `https://lull.family/terms`
- Support: `https://lull.family/support`
