# GQLD302: Ruby requires an input GraphQL cannot provide

- Cause: a required Ruby keyword has no runtime GraphQL argument or extra, the resolver requires a positional argument, or a class method for `resolve_static:`, `resolve_each:` or `resolve_batch:` does not take `context`, `object, context` or `objects, context` first.
- Runtime impact: resolver dispatch raises a missing keyword or wrong-number-of-arguments error.
- Fix: rename/remove the keyword, declare the matching GraphQL argument, or change positional parameters to keywords.
- False positives: extensions may supply unknown values; model them as extras or accept `**arguments` too.
- Suppression: use `graphql-doctor:disable GQLD302`.
