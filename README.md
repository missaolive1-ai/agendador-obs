<p align="center">
  <picture>
    <source media="(prefers-color-scheme: dark)" srcset="imagens/missao-live-branca.png">
    <img src="imagens/missao-live-escura.png" width="160" alt="Missão Live">
  </picture>
</p>

<h1 align="center">Agendador de Transmissão para OBS</h1>

<p align="center">
  <b>O OBS começa e termina a live sozinho, no horário marcado.</b><br>
  Contagem regressiva, cena ao vivo, encerramento e Stop automático. Grátis.
</p>

<p align="center">
  <a href="../../releases/latest"><b>⬇ BAIXAR</b></a> &nbsp;·&nbsp;
  <a href="https://youtu.be/r95i-UIBfuE"><b>▶ VÍDEO TUTORIAL</b></a> &nbsp;·&nbsp;
  <a href="https://livepix.gg/missaolive"><b>♥ APOIAR PELO LIVEPIX</b></a>
</p>

---

## O que ele faz

- **Até 10 eventos por dia**: cada um com nome, horário de início e de fim. Repete todo dia; à meia-noite a agenda recomeça.
- **Contagem regressiva** numa cena própria, com uma fonte de texto mostrando os segundos.
- **Cena ao vivo** no fim da contagem, com transição em milissegundos.
- **Encerramento**: troca para a cena de fim, espera alguns segundos e para a transmissão.
- **Servidor e chave RTMP por evento** (YouTube, Facebook, servidor próprio…), aplicados antes de começar. Usuário e senha opcionais.
- **Tolerância de atraso**: se o OBS abriu alguns minutos depois do horário, o evento ainda começa.
- **Teste de 10 segundos**: aplica o RTMP, mostra a contagem, transmite 10 s e para.
- **Exportar / importar** a agenda em JSON.

## Duas versões

| | Script Lua | Versão Web |
|---|---|---|
| Onde roda | Dentro do OBS (Ferramentas → Scripts) | Numa página aberta no navegador |
| Precisa de | Só o OBS 28+ | OBS WebSocket ligado |
| Arquivo | `agendador.lua` (PT) · `scheduler.en.lua` (EN) | `agendador-web.html` (PT) · `scheduler-web.en.html` (EN) |

![Versão Web](imagens/versao-web.png)

## Como instalar — Script Lua (recomendado)

1. Baixe o `.zip` em **[Releases](../../releases/latest)** e extraia.
2. No OBS: **Ferramentas → Scripts → +** e escolha `agendador.lua`.
3. Crie as cenas que vai usar: contagem (opcional), ao vivo e encerramento (opcional). Para a contagem, uma fonte de **Texto (GDI+)** no Windows ou **Texto (FT2)** no Mac/Linux.
4. Em cada evento (Slot): marque **Ativo**, preencha **Nome**, **Início**, **Fim**, as cenas, os segundos da contagem, a **RTMP URL** e a **RTMP Chave**.
5. Marque **Ativar agendador** e deixe o OBS aberto. Use **Testar slot (10s)** antes do primeiro uso.

## Como usar — Versão Web

1. No OBS: **Ferramentas → Configurações do WebSocket** → ative o servidor (porta 4455). Anote a senha, se houver.
2. Abra `agendador-web.html` no navegador, no mesmo PC do OBS.
3. Clique em **Conectar**, depois **Atualizar cenas**, e monte os slots.
4. Deixe a página aberta: ela dispara os eventos no horário. A agenda fica salva no navegador.

## Bom saber

- O agendador não muda o servidor RTMP enquanto o OBS já está transmitindo.
- A chave de transmissão fica salva nas configurações do OBS (script) ou do navegador (web), só no seu computador.
- Um evento não dispara duas vezes no mesmo dia.
- Requisitos: OBS Studio 28 ou mais novo · Windows, macOS ou Linux.

---

<p align="center">
  Feito pela <b>Missão Live</b> · <a href="https://missaolive.com.br/projetos/">outros projetos</a> · <a href="https://livepix.gg/missaolive">apoiar</a>
</p>
