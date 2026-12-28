# Diagnostic reference

Each diagnostic page explains the cause, runtime impact, fix, possible false positives, and suppression options.
Read one from the command line with:

```sh
bundle exec graphql-doctor explain GQLD301
```

| Code | Diagnostic | Default |
| --- | --- | --- |
| [GQLD101](GQLD101.md) | Schema boot failed | error |
| [GQLD102](GQLD102.md) | Source-only field | info, disabled |
| [GQLD103](GQLD103.md) | Dynamic definition | info, disabled |
| [GQLD104](GQLD104.md) | Ruby parse failed | error |
| [GQLD201](GQLD201.md) | Resolver method not found | warning |
| [GQLD202](GQLD202.md) | Explicit resolver method not found | error |
| [GQLD203](GQLD203.md) | Explicit field method not found | error |
| [GQLD204](GQLD204.md) | Resolver method is not public | warning |
| [GQLD205](GQLD205.md) | Invalid or ignored prepare or load method | error |
| [GQLD206](GQLD206.md) | Dataloader loads for one object at a time | warning |
| [GQLD301](GQLD301.md) | GraphQL keyword is not accepted | error |
| [GQLD302](GQLD302.md) | Ruby requires an input GraphQL cannot provide | error |
| [GQLD303](GQLD303.md) | Optional GraphQL argument is required by Ruby | error |
| [GQLD305](GQLD305.md) | Unknown optional Ruby keyword | info, disabled |
| [GQLD306](GQLD306.md) | GraphQL extra is not accepted | error |
| [GQLD307](GQLD307.md) | Callback signature mismatch | error |
| [GQLD401](GQLD401.md) | Resolver or mutation is unregistered | warning |

Configure severities and opt-in checks under `checks` in `.graphql-doctor.yml`. See the project [README](../../README.md#configuration) for configuration and suppression examples.
