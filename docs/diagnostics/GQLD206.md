# GQLD206: Dataloader loads for one object at a time

- Cause: `Execution::Next` is the default of the schema, and the method of a field with `resolve_each:` or `resolve_legacy_instance_method:` uses the dataloader. `Execution::Next` calls such a method for one object after the other and waits for each, while the legacy runtime collected the keys of all objects.
- Runtime impact: the result is right, but a list of 20 objects takes 20 queries instead of one.
- Fix: load for all objects in a class method, or use `dataload:` for a record or an association. Resolver classes load together and need no change.

  ```ruby
  field :author, Types::UserType, resolve_batch: true
  def self.author(posts, context)
    context.dataload_all_records(User, posts.map(&:author_id))
  end

  field :author, Types::UserType, dataload: { association: true }
  ```

- False positives: a type of which a query never loads more than one object. The root types are not reported.
- Limits: a dataloader that another method calls is not found.
- Suppression: use `graphql-doctor:disable GQLD206`.
