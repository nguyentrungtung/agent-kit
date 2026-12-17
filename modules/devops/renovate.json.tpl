{
  "$schema": "https://docs.renovatebot.com/renovate-schema.json",
  "extends": [
    "config:recommended"
  ],
  "schedule": [
    "before 6am on Monday"
  ],
  "prConcurrentLimit": 5,
  "branchPrefix": "renovate/",
  "semanticCommits": "enabled",
  "semanticCommitType": "build",
  "semanticCommitScope": "deps",
  "packageRules": [
    {
      "description": "Group minor and patch updates weekly to limit MR churn",
      "matchUpdateTypes": [
        "minor",
        "patch"
      ],
      "groupName": "minor and patch dependencies"
    },
    {
      "description": "Use ci(deps) scope for GitLab CI container images",
      "matchManagers": [
        "gitlabci",
        "gitlabci-include"
      ],
      "semanticCommitType": "ci"
    }
  ]
}
