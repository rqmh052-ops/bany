// Client ID الخاص بتطبيق GitHub OAuth (Device Flow مفعّل في إعدادات التطبيق على GitHub).
// لا حاجة لأي Client Secret.
const String kGithubClientId = 'Ov23ctlZHaXt8SV1TbFK';

// البادئة المخفية الإجبارية لأسماء المستودعات التي ينشئها التطبيق، والوسم الخاص بها.
const String kRepoPrefix = 'bynBuild-';
const String kAppTopic = 'bynbuild-app';

final RegExp _validRepoNameRe = RegExp(r'^[A-Za-z0-9._-]+$');

/// يحوّل الاسم الذي يكتبه المستخدم إلى اسم المستودع الفعلي على GitHub بإضافة البادئة المخفية.
String toRepoName(String userName) {
  final clean = userName.trim();
  if (clean.toLowerCase().startsWith(kRepoPrefix.toLowerCase())) {
    return '$kRepoPrefix${clean.substring(kRepoPrefix.length)}';
  }
  return '$kRepoPrefix$clean';
}

/// يحذف البادئة المخفية من اسم المستودع لعرضه للمستخدم في الواجهة فقط.
String displayName(String repoName) {
  if (repoName.toLowerCase().startsWith(kRepoPrefix.toLowerCase())) {
    final stripped = repoName.substring(kRepoPrefix.length);
    if (stripped.isNotEmpty) return stripped;
  }
  return repoName;
}

/// يتحقق من صلاحية اسم المشروع قبل الإرسال. يرجع null عند الصحة أو رسالة خطأ عربية.
String? validateProjectName(String raw) {
  final name = raw.trim();
  if (name.isEmpty) {
    return 'يرجى إدخال اسم المشروع';
  }
  if (name == '.' || name == '..') {
    return 'اسم المشروع غير صالح';
  }
  if (!_validRepoNameRe.hasMatch(name)) {
    return 'اسم المشروع يجب أن يحتوي على أحرف إنجليزية وأرقام و - و _ و . فقط بدون فراغات';
  }
  if (toRepoName(name).length > 100) {
    return 'اسم المشروع طويل جداً (الحد الأقصى ${100 - kRepoPrefix.length} حرفاً)';
  }
  return null;
}
