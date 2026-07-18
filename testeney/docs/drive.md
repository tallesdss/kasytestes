# Drive (ride-hailing)

O módulo Drive adiciona um fluxo completo de **ride-hailing** ao app: o usuário pede corrida como **passageiro** ou entra no **modo motorista** para aceitar solicitações por perto. O mapa usa **Mapbox**; rota e preço são calculados no **servidor**, não no cliente.

- **Três backends.** Firebase (Cloud Functions + triggers), Supabase (Edge Function + SQL) e API REST (endpoints documentados no README do patch) expõem o mesmo contrato.
- **Sem papéis fixos.** Qualquer usuário logado pode pedir corrida. Quem preenche o onboarding de motorista ganha um perfil `drivers/{uid}` e pode ficar online.
- **Preço = estimativa.** O valor na tela vem do backend (tarifa base + km + minuto). O kit **não processa pagamento**. Para cobrar de verdade, integre Stripe ou outro gateway no seu servidor.

> **Atenção:** o preço exibido é apenas uma estimativa. Pagamento real exige integração futura (o kit já traz [Stripe web](https://kasy.dev/docs/funcionalidades/stripe) como módulo separado).

## Ligar / desligar

Drive não vem no modo Rápido por padrão. Para adicionar num projeto existente:

```
kasy add drive
```

O comando pergunta o token Mapbox (`pk.…`) e os coeficientes de preço, grava `MAPBOX_ACCESS_TOKEN` no `.env`, semeia `DRIVE_*` no ambiente do servidor e tenta gravar o token como secret (Firebase/Supabase).

```
kasy remove drive
```

Remove a feature, rotas, dependência Mapbox e flag `withDrive`.

Configure depois a qualquer momento com `kasy configure` (seção "Drive (Ride-hailing)") ou `kasy configure drive`.

## Configuração

### Cliente (Flutter)

| Variável | Onde | Uso |
| --- | --- | --- |
| `MAPBOX_ACCESS_TOKEN` | `.env` / `--dart-define` | Tiles e mapa no app |

Obtenha em [account.mapbox.com](https://account.mapbox.com/access-tokens/). Use token público (`pk.…`).

### Servidor (Firebase / Supabase)

| Variável | Onde | Padrão |
| --- | --- | --- |
| `MAPBOX_ACCESS_TOKEN` | Secret | (obrigatório para rotas) |
| `DRIVE_BASE_FARE` | `functions/.env` ou Supabase secret | `5` |
| `DRIVE_PRICE_PER_KM` | idem | `1.5` |
| `DRIVE_PRICE_PER_MIN` | idem | `0.25` |
| `DRIVE_CURRENCY` | idem | `USD` |

No Firebase, `kasy configure drive` grava os coeficientes em `functions/.env` e o token via `firebase functions:secrets:set MAPBOX_ACCESS_TOKEN`. No Supabase, os mesmos valores viram `supabase secrets set`.

No backend **API REST**, coloque os coeficientes no `.env` do seu servidor e implemente os endpoints descritos no README do patch.

## Testar em debug

1. Rode `kasy run` com `withDrive` ligado.
2. Abra **Configurações** e toque no tile **Drive**.
3. Teste **Pedir corrida** e **Modo motorista** (use duas contas ou dispositivos para o fluxo completo).

Sem `MAPBOX_ACCESS_TOKEN`, o hub abre mas o mapa não carrega tiles. Sem deploy do backend, a solicitação de corrida falha ao chamar o servidor.

## Fluxo na UI

| Tela | Rota (nome) | Papel |
| --- | --- | --- |
| Hub | `drive` | Escolhe passageiro ou motorista |
| Pedir corrida | `driveRequest` | Passageiro: embarque, destino, estimativa |
| Acompanhar | `driveRideTracking` | Passageiro: status em tempo real |
| Onboarding motorista | `driveDriverOnboarding` | Primeiro cadastro do veículo |
| Home motorista | `driveDriverHome` | Online/offline, aceitar corridas |
| Corrida ativa (motorista) | `driveDriverRide` | Navegação até concluir |

Push notifications disparam quando uma corrida é criada ou muda de status (implementação varia por backend).

## Backend de referência

| Backend | Implementação |
| --- | --- |
| Firebase | `functions/src/drive/drive_functions.ts` (callables) + `triggers.ts` |
| Supabase | Edge Function `request-ride` + migration `20240101000017_drive.sql` |
| API REST | `POST /drive/rides`, `POST /drive/rides/{id}/accept`, etc. |

Depois de configurar secrets, faça deploy:

- **Firebase:** `kasy deploy`
- **Supabase:** `supabase db push` e `supabase functions deploy request-ride`

## Produção

Checklist mínimo:

1. Token Mapbox no `.env` do app **e** como secret do servidor
2. Coeficientes `DRIVE_*` ajustados à sua região/moeda
3. Functions ou migration deployadas
4. Permissão de localização testada em iOS e Android reais
5. Estratégia de pagamento definida (Stripe ou outro), se for cobrar

O kit não inclui split de pagamento motorista/plataforma. Isso fica no seu backend quando integrar cobrança.

## Removendo Drive

`kasy remove drive` desliga o módulo e remove código gerado. Faça commit antes se tiver customizado telas do Drive.
