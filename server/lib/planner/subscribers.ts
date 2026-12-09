/**
 * Modules that listen for saved plans register here. The plan-save path imports this file, so
 * a listener is in place in every serverless function that can save a plan.
 *
 * To subscribe: add one import of a module that calls `onPlanSaved(...)` when it loads, for
 * example `import "@/lib/nudges/register";`.
 */
export {};
