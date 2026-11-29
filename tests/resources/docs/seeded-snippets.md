# Seeded doc-snippet fixture

DocSnippetSpec points the check at this file to prove that it reports broken
snippets. Keep it outside `docs/` so the guide check never scans it.

```boxlang
program = Effect::succeed( 1 ).map( ( value ) => value + 1 );
// a comment that mentions value -> value is not a lambda
label = "strings may contain -> too";
```

```boxlang
outer = 2;
program = Effect::succeed( 1 ).map( value -> value + outer );
```

```bash
echo "shell blocks are ignored -> even with arrows"
```

```boxlang
program = Effect::succeed( 1 ).map( ( value ) => {
```

```boxlang
/**
 * Doc comment alignment spaces are allowed.
 */
program = Effect::suspend( () =>
    Effect::succeed( 1 )
);
```
