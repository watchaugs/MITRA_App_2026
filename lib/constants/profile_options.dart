// Profile choices shared by the setup wizard and Edit Profile, so the two
// screens never drift. Saved values stay in English (the dashboard and
// telemetry read them as-is); only the labels on screen are translated.

/// Gender values saved to Firestore (`gender`).
const kGenders = ['Male', 'Female', 'Other'];

/// Who owns the phone (`mobile_belongs_to`). "Other" is no longer offered:
/// a profile saved with it is asked to choose again.
const kMobileOwners = ['Father', 'Mother', 'Self'];

const kGenderEmoji = {'Male': '👦', 'Female': '👧', 'Other': '🧒'};
const kMobileOwnerEmoji = {'Father': '👨', 'Mother': '👩', 'Self': '🙋'};

/// Names the app fills in by itself when none was given (auth store and
/// splash default to "Student"). They must never show up in the name box.
const _kPlaceholderNames = {'student', 'app student'};

/// The saved name, or '' when it is only a placeholder.
String realNameOrEmpty(String? name) {
  final n = (name ?? '').trim();
  return _kPlaceholderNames.contains(n.toLowerCase()) ? '' : n;
}
