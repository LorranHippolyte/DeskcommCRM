/**
 * A PRÉVIA da importação do histórico do WhatsApp (#999): antes de importar,
 * quantas conversas, mensagens, áudios e imagens a janela traz.
 *
 * Mora aqui, e não na rota, porque fala com o servidor do canal: a rota não
 * nomeia o transporte (`pnpm lint:channels`).
 *
 * ─── Teto de custo ──────────────────────────────────────────────────────────
 *
 * A prévia roda dentro do pedido HTTP de quem clicou, então tem teto: no
 * máximo `TETO_DE_CHAMADAS_DA_PREVIA` chamadas ao canal e um prazo para responder.
 * Conta as mensagens do acervo desde as mais recentes. Se a varredura completar,
 * consulta a lista e lê por chat apenas as conversas que faltaram. Se o teto ou
 * o prazo acabar antes do fim, devolve a contagem parcial já acumulada.
 *
 * Mesmos critérios da rodada (`rodada.ts`): conversa entra se a última
 * mensagem é da janela ou se o canal não diz a data; grupo e status o cliente
 * já tira; reação e mensagem sem id não contam; a conversa só termina com
 * `lidas === 0`. Áudio e imagem pelo mesmo tipo que o mapeador marca como
 * `pendente` (`resolveMessageType`).
 *
 * ─── Escopo `so_crm` ────────────────────────────────────────────────────────
 *
 * Com `so_crm` a prévia conta só o que a rodada importaria: cada chat precisa
 * casar uma ficha viva (`fichaDoCrmParaOChat`). O ID do chat e os telefones
 * das mensagens podem confirmar a ficha já durante a varredura. Se ela
 * completar, as resoluções de @lid que faltarem usam o mesmo teto de chamadas.
 */
import type { SupabaseClient } from "@supabase/supabase-js";

import { lerGuardarHistorico } from "@/lib/channels/acervo-do-historico";
import {
  fichaDoCrmParaOChat,
  telefonesDoChatParaFicha,
  type EscopoDaImportacao,
} from "@/lib/channels/historico/fichas-do-crm";
import {
  chaveDaConversa,
  PAGINA_DO_ACERVO,
  type CanalDaDescoberta,
  type PaginaDaJanela,
} from "@/lib/channels/historico/descoberta";
import { MARGEM_PARA_CHAMADA_MS } from "@/lib/channels/historico/prazo";
import { getWahaClient } from "@/lib/waha/client";
import { ehReacao, parseChatId, resolveMessageType, type WahaPayload } from "@/lib/waha/ingest";

export interface PreviaDoHistorico {
  conversas: number;
  mensagens: number;
  audios: number;
  imagens: number;
  /** ISO do início da janela. */
  desde: string;
  /** `true` quando o teto ou o prazo acabou antes do fim: os números são "pelo menos". */
  parcial: boolean;
}

/** Chamadas ao canal que uma prévia pode gastar. */
export const TETO_DE_CHAMADAS_DA_PREVIA = 100;

const PAGINA_DE_CONVERSAS = 50;
const PAGINA_DE_MENSAGENS = 100;
const SEGUNDOS_POR_DIA = 86_400;
// A margem de uma chamada faz parte dos 95 s. A tela espera 120 s.
const PRAZO_DA_PREVIA_MS = 95_000;

type Contagem = Pick<PreviaDoHistorico, "mensagens" | "audios" | "imagens">;

function contarMensagem(contagem: Contagem, p: WahaPayload) {
  if (!p.id || ehReacao(p)) return;
  contagem.mensagens += 1;
  const tipo = resolveMessageType(p);
  if (tipo === "audio") contagem.audios += 1;
  else if (tipo === "image") contagem.imagens += 1;
}

interface ConversaDaPrevia {
  chatId: string;
  comFicha: boolean;
  telefones: Set<string>;
  pendentes: Contagem;
}

/** O pedaço do cliente do canal que a prévia usa (dublável no teste). */
export interface CanalDaPrevia extends CanalDaDescoberta {
  paginaDeConversas(
    session: string,
    opts: { limit: number; offset: number },
  ): Promise<{ conversas: Array<{ chatId: string; ultimaEm: number | null; posicao: number }>; lidas: number }>;
  paginaDeMensagens(
    session: string,
    chatId: string,
    opts: PaginaDaJanela,
  ): Promise<{ mensagens: WahaPayload[]; lidas: number }>;
  /** Só o escopo `so_crm` usa: o telefone que o canal conhece para um @lid. */
  resolvePhoneForLid?(session: string, lid: string): Promise<string | null>;
}

export interface SessaoDoHistorico {
  guardarHistorico: boolean;
  /** Nome da sessão no servidor do canal; `null` quando a conexão ainda não tem sessão. */
  nomeNoCanal: string | null;
}

/** A conexão, só se é da organização e não está arquivada. `null` = não achei. */
export async function lerSessaoDoHistorico(
  db: SupabaseClient,
  organizationId: string,
  canalId: string,
): Promise<SessaoDoHistorico | null> {
  const { data, error } = await db
    .from("channel_sessions")
    .select("metadata, waha_session_name")
    .eq("organization_id", organizationId)
    .eq("id", canalId)
    .is("archived_at", null)
    .maybeSingle();
  if (error) throw new Error(`sessao_leitura: ${error.message}`);
  if (!data) return null;
  const linha = data as { metadata?: unknown; waha_session_name?: string | null };
  return { guardarHistorico: lerGuardarHistorico(linha.metadata), nomeNoCanal: linha.waha_session_name ?? null };
}

/**
 * @param admin cliente administrador: só o escopo `so_crm` o usa (a ficha).
 * @param organizationId organização da importação; vem da conexão, nunca do corpo do pedido.
 * @param escopo `todos` (como sempre) ou `so_crm` (só chats com ficha viva).
 */
export async function calcularPrevia(
  admin: SupabaseClient,
  organizationId: string,
  escopo: EscopoDaImportacao,
  nomeNoCanal: string,
  dias: number,
  opts: { canal?: CanalDaPrevia; agora?: number; tetoDeChamadas?: number } = {},
): Promise<PreviaDoHistorico> {
  const canal = opts.canal ?? getWahaClient();
  if (!canal) throw new Error("canal_nao_configurado");
  const teto = opts.tetoDeChamadas ?? TETO_DE_CHAMADAS_DA_PREVIA;
  const agora = Math.floor((opts.agora ?? Date.now()) / 1000);
  const desde = agora - dias * SEGUNDOS_POR_DIA;
  const ultimoSegundoFechado = agora - 1;
  let ate: number | undefined;
  const prazo = performance.now() + PRAZO_DA_PREVIA_MS;
  const r: PreviaDoHistorico = {
    conversas: 0,
    mensagens: 0,
    audios: 0,
    imagens: 0,
    desde: new Date(desde * 1000).toISOString(),
    parcial: false,
  };
  let chamadas = 0;
  const temTempo = () => prazo - performance.now() >= MARGEM_PARA_CHAMADA_MS;
  const cabe = () => {
    if (chamadas < teto && temTempo()) return true;
    r.parcial = true;
    return false;
  };
  const confirmarFicha = (chat: ConversaDaPrevia) => {
    chat.comFicha = true;
    r.conversas += 1;
    r.mensagens += chat.pendentes.mensagens;
    r.audios += chat.pendentes.audios;
    r.imagens += chat.pendentes.imagens;
  };

  // Conta as mensagens de um chat a partir de `primeira` (já lida) ou da página 0.
  // `false` = o teto acabou no meio.
  const contarMensagens = async (
    chatId: string,
    primeira?: { mensagens: WahaPayload[]; lidas: number },
  ): Promise<boolean> => {
    let pagina = primeira;
    for (let offset = 0; ; ) {
      if (!pagina) {
        if (!cabe()) return false;
        chamadas += 1;
        pagina = await canal.paginaDeMensagens(nomeNoCanal, chatId, {
          limit: PAGINA_DE_MENSAGENS,
          offset,
          desde,
          ate,
        });
      }
      if (pagina.lidas === 0) return true;
      for (const p of pagina.mensagens) contarMensagem(r, p);
      offset += pagina.lidas;
      pagina = undefined;
    }
  };

  // 1. As páginas mais recentes já alimentam os totais, mesmo que a busca pare aqui.
  const encontrados = new Map<string, ConversaDaPrevia>();
  if (canal.paginaDeConversasNoAcervo) {
    const idsContados = new Set<string>();
    let offset = 0;
    while (cabe()) {
      chamadas += 1;
      const pagina = await canal.paginaDeConversasNoAcervo(nomeNoCanal, {
        limit: PAGINA_DO_ACERVO,
        offset,
        desde,
        ate: ultimoSegundoFechado,
        ordem: "desc",
        incluirMensagens: true,
      });
      if (!pagina) {
        if (offset > 0) return { ...r, parcial: true };
        break;
      }
      ate = ultimoSegundoFechado;
      if (pagina.lidas === 0) break;
      for (const { chatId, mensagens = [] } of pagina.conversas) {
        const chave = chaveDaConversa(chatId);
        const anterior = encontrados.get(chave);
        const chat = anterior ?? {
          chatId, comFicha: false, telefones: new Set<string>(), pendentes: { mensagens: 0, audios: 0, imagens: 0 },
        };
        encontrados.set(chave, chat);
        if (!anterior && escopo === "todos") r.conversas += 1;
        const contagem = escopo === "todos" || chat.comFicha ? r : chat.pendentes;
        for (const p of mensagens) {
          if (!p.id) continue;
          const id = p.id.replace(chatId, chave);
          if (idsContados.has(id)) continue;
          idsContados.add(id);
          contarMensagem(contagem, p);
        }
        if (escopo === "todos" || chat.comFicha) continue;
        const novos = telefonesDoChatParaFicha(chatId, null, mensagens).filter((t) => !chat.telefones.has(t));
        if (anterior && novos.length === 0) continue;
        // A consulta de ficha também precisa caber no prazo, mesmo sem gastar chamada ao canal.
        if (!temTempo()) return { ...r, parcial: true };
        for (const telefone of novos) chat.telefones.add(telefone);
        const ficha = await fichaDoCrmParaOChat(admin, {
          organizationId, telefones: novos, lid: anterior ? null : parseChatId(chatId).lid,
        });
        if (ficha) confirmarFicha(chat);
      }
      offset += pagina.lidas;
    }
    if (r.parcial) return r;
  }

  // 2. Da lista, só os chats que ainda não apareceram nas mensagens do acervo.
  const naJanela = new Map<string, string>();
  for (let offset = 0; ; ) {
    if (!cabe()) break;
    chamadas += 1;
    const pagina = await canal.paginaDeConversas(nomeNoCanal, { limit: PAGINA_DE_CONVERSAS, offset });
    if (pagina.lidas === 0) break;
    for (const c of pagina.conversas) {
      const chave = chaveDaConversa(c.chatId);
      if (!encontrados.has(chave) && (c.ultimaEm === null || c.ultimaEm >= desde)) naJanela.set(chave, c.chatId);
    }
    offset += pagina.lidas;
  }
  // Conta ANTES de sair pelo teto: lista cortada ainda é "pelo menos N".
  // No `so_crm` a conta vem só depois de conferir cada ficha (abaixo).
  if (escopo === "todos") r.conversas += naJanela.size;
  if (r.parcial) return r;

  // Escopo `todos`: conta por chat só o que veio exclusivamente da lista.
  if (escopo === "todos") {
    for (const chatId of naJanela.values()) {
      if (!(await contarMensagens(chatId))) return r;
    }
    return r;
  }

  // O acervo inteiro já foi lido. Para os @lid ainda sem ficha, falta só
  // experimentar o telefone que o canal conhece fora das mensagens.
  if (canal.resolvePhoneForLid) {
    for (const chat of encontrados.values()) {
      const lid = parseChatId(chat.chatId).lid;
      if (chat.comFicha || !lid) continue;
      if (!cabe()) return r;
      chamadas += 1;
      const telefone = await canal.resolvePhoneForLid(nomeNoCanal, lid);
      const novos = telefonesDoChatParaFicha(chat.chatId, telefone, []).filter((t) => !chat.telefones.has(t));
      if (novos.length === 0) continue;
      if (!temTempo()) return { ...r, parcial: true };
      const ficha = await fichaDoCrmParaOChat(admin, { organizationId, telefones: novos, lid: null });
      if (ficha) confirmarFicha(chat);
    }
  }

  // Escopo `so_crm` para chats que vieram só da lista.
  for (const chatId of naJanela.values()) {
    if (!cabe()) return r;
    const lid = parseChatId(chatId).lid;
    let telefoneDoLid: string | null = null;
    if (lid && canal.resolvePhoneForLid) {
      if (!cabe()) return r;
      chamadas += 1;
      telefoneDoLid = await canal.resolvePhoneForLid(nomeNoCanal, lid);
    }
    if (!cabe()) return r;
    chamadas += 1;
    const primeira = await canal.paginaDeMensagens(nomeNoCanal, chatId, {
      limit: PAGINA_DE_MENSAGENS,
      offset: 0,
      desde,
      ate,
    });
    // Erro na busca da ficha LANÇA: a rota mostra o erro, em vez de um número falso.
    const ficha = await fichaDoCrmParaOChat(admin, {
      organizationId,
      telefones: telefonesDoChatParaFicha(chatId, telefoneDoLid, primeira.mensagens),
      lid,
    });
    if (!ficha) continue;
    r.conversas += 1;
    if (!(await contarMensagens(chatId, primeira))) return r;
  }
  return r;
}
