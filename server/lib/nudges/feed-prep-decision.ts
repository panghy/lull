/**
 * Zero-dependency predicate identifying `decision` event payloads that belong to a `feed_prep`
 * ("Prepare a bottle") reminder rather than a sleep/dream-feed nudge or planner decision card.
 */
export function isFeedPrepDecisionPayload(payload: unknown): boolean {
  if (!payload || typeof payload !== "object") return false;
  const { promptId, category, prediction } = payload as {
    promptId?: unknown;
    category?: unknown;
    prediction?: unknown;
  };
  if (typeof promptId === "string" && promptId.includes(":")) {
    return promptId.endsWith(":feed_prep");
  }
  if (typeof category === "string" && category.toUpperCase() === "PREPARE_BOTTLE") {
    return true;
  }
  return typeof prediction === "string" && prediction.includes("@");
}
