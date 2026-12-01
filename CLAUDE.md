# nogaria_Outlet

> **Skills obrigatórias.** Invoque **sempre** a skill `clean-dev` antes de escrever ou editar a primeira linha de código de qualquer tarefa — feature, correção de bug, refactor, migration, teste, script, config, revisão. Sem exceção, por menor que seja a mudança. Antes de todo `git push`, deploy ou `supabase db push`, invoque a skill `local-gate` e rode `npm run verify:local` (sem Docker: `npm run verify:local:fast`; o hook de pre-push roda o gate rápido sozinho). Ao terminar a tarefa: `npm run verify:local:down` (derruba a stack local, preserva o volume). PR nasce em draft e só vira "ready" com o gate local verde.

## Comandos

```bash
npm run dev                # Vite
npm run lint               # eslint
npm test                   # suíte unitária (scripts/test_*.mjs em série)
npm run build              # vite build
npm run verify:local:fast  # lint + test + build, sem Docker
npm run verify:local       # + migrations do zero no Supabase local (db reset)
npm run verify:local:down  # derruba a stack local
```

Testes com Postgres efêmero (`npm run test:*docker`, `test:integrado`) sobem e removem o próprio container.

## Ambiente local

- Supabase local na faixa de portas 556xx (`supabase/config.toml`, `project_id = "nogaria-outlet"`).
- Workflows do GitHub Actions só por `workflow_dispatch`.
