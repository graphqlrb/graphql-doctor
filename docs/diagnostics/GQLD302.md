# GQLD302: Ruby requires an unknown keyword

- Cause: a required Ruby keyword has no runtime GraphQL argument or extra.
- Runtime impact: resolver dispatch raises a missing keyword error.
- Fix: rename/remove the keyword or declare the matching GraphQL argument.
- False positives: extensions may supply unknown values; model them as extras or accept `**arguments`.
- Suppression: use `graphql-doctor:disable GQLD302`.
