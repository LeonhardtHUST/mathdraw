// Only for GitHub-verified Dependabot PR commits. Main and human commits use
// the original repository policy, including the 50-code-point subject limit.
import base from "./commitlint.config.mjs";

const botSubject = (parsed) => {
  const subject = parsed.subject || "";
  if (!/[\u4e00-\u9fa5]/.test(subject)) {
    return [false, "自动更新简述仍须含中文"];
  }
  if (/[。．.；;]$/.test(subject)) {
    return [false, "简述结尾不得加句号或分号"];
  }
  return [true, ""];
};

export default {
  ...base,
  plugins: [{ rules: { "chinese-subject": botSubject } }],
  rules: {
    ...base.rules,
    "header-max-length": [2, "always", 250],
    "subject-max-length": [0],
  },
};
