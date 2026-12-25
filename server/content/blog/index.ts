// Every blog post, keyed by URL slug. Add a post by adding a module that default-exports
// its Markdown (front matter + body) and listing it here. Posts are bundled at build
// time, so the site never reads the file system at runtime.
import bestFreeBabySleepTrackers from "./best-free-baby-sleep-trackers-for-i-phone-which-include-nap-advice";
import bestBabyNapAndBedtimePlannersForIPad from "./best-baby-nap-and-bedtime-planners-for-i-pad-with-free-trials";
import bestFreeSharedBabyTrackerAppsForParentsAndABabysitter from "./best-free-shared-baby-tracker-apps-for-parents-and-a-babysitter";
import bestIPhoneBabySleepPlannersUnder15 from "./best-i-phone-baby-sleep-planners-under-15-a-month-naps-and-bedtime-compared";
import bestSharedBabyCareAppsForSixCaregiversUnder15 from "./best-shared-baby-care-apps-for-six-caregivers-under-15-a-month-total";

export const POST_SOURCES: Readonly<Record<string, string>> = {
  "best-free-baby-sleep-trackers-for-i-phone-which-include-nap-advice": bestFreeBabySleepTrackers,
  "best-i-phone-baby-sleep-planners-under-15-a-month-naps-and-bedtime-compared": bestIPhoneBabySleepPlannersUnder15,
  "best-baby-nap-and-bedtime-planners-for-i-pad-with-free-trials": bestBabyNapAndBedtimePlannersForIPad,
  "best-free-shared-baby-tracker-apps-for-parents-and-a-babysitter": bestFreeSharedBabyTrackerAppsForParentsAndABabysitter,
  "best-shared-baby-care-apps-for-six-caregivers-under-15-a-month-total": bestSharedBabyCareAppsForSixCaregiversUnder15,
};
