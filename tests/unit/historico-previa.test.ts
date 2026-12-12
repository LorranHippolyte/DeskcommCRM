import { describe, expect, it, vi } from "vitest";
import type * as FichasDoCrm from "@/lib/channels/historico/fichas-do-crm";

// ingest.ts importa @/lib/audit (→ supabase/server → validação de env).
vi.mock("@/lib/audit", () => ({ audit: vi.fn() }));

// A ficha do escopo `so_crm`: só o telefone 5511900000001 tem ficha viva nesta organização.
const fichas = vi.hoisted(() => ({ comFicha: new Set<string>(["5511900000001"]) }));
vi.mock("@/lib/channels/historico/fichas-do-crm", async (orig) => ({
  ...(await orig<typeof FichasDoCrm>()),
  fichaDoCrmParaOChat: async (_admin: unknown, args: { telefones: string[] }) =>
    args.telefones.some((t) => fichas.comFicha.has(t)) ? { contactId: "ct-1" } : null,
}));

import { calcularPrevia, TETO_DE_CHAMADAS_DA_PREVIA } from "@/lib/channels/historico/previa";

/**
 * A PRÉVIA da importação do histórico (#999): quantas conversas, mensagens,
 * áudios e imagens a janela traz, com teto de custo de chamadas ao canal.
 * Quando o teto acaba antes do fim, a prévia diz `parcial: true` e a tela lê
 * "pelo menos".
 */
const AGORA = Date.UTC(2026, 9, 20, 12, 0, 0);
const DIA = 86_400;
const desde90 = Math.floor(AGORA / 1000) - 90 * DIA;
const ADMIN = {} as never;
const ORG = "org-1";

function canalDeMentira(chats: Array<{ id: string; ts: number | null }>, msgs: Record<string, Array<Record<string, unknown>>>) {
  const chamadas: string[] = [];
  return {
    chamadas,
    paginaDeConversas: vi.fn(async (_s: string, o: { limit: number; offset: number }) => {
      chamadas.push(`chats@${o.offset}`);
      const fatia = chats.slice(o.offset, o.offset + o.limit);
      return {
        conversas: fatia
          .map((c, i) => ({ chatId: c.id, ultimaEm: c.ts, posicao: o.offset + i }))
          .filter((c) => !c.chatId.endsWith("@g.us")),
        lidas: fatia.length,
      };
    }),
    paginaDeMensagens: vi.fn(async (_s: string, chatId: string, o: { limit: number; offset: number; desde: number }) => {
      chamadas.push(`msgs:${chatId}@${o.offset}`);
      const todas = (msgs[chatId] ?? []).filter((m) => (m.timestamp as number) >= o.desde);
      const fatia = todas.slice(o.offset, o.offset + o.limit);
      return { mensagens: fatia as never[], lidas: fatia.length };
    }),
  };
}

const m = (id: string, extra: Record<string, unknown> = {}) => ({ id, timestamp: desde90 + 100, from: "5511999990000@c.us", body: "oi", ...extra });

describe("prévia da importação do histórico (#999)", () => {
  it("conta conversas na janela (ou sem data), mensagens, áudios e imagens; grupo e conversa antiga ficam fora", async () => {
    const canal = canalDeMentira(
      [
        { id: "a@c.us", ts: desde90 + 10 },
        { id: "b@c.us", ts: null },
        { id: "velha@c.us", ts: desde90 - 10 },
        { id: "grupo@g.us", ts: desde90 + 10 },
      ],
      {
        "a@c.us": [
          m("1"),
          m("2", { hasMedia: true, media: { mimetype: "audio/ogg" }, type: "ptt", _data: { type: "ptt" } }),
          m("3", { hasMedia: true, media: { mimetype: "image/jpeg" }, type: "image", _data: { type: "image" } }),
        ],
        "b@c.us": [m("4")],
        "velha@c.us": [m("5")],
      },
    );
    const p = await calcularPrevia(ADMIN, ORG, "todos", "sessao", 90, { canal, agora: AGORA });
    expect(p).toEqual({
      conversas: 2,
      mensagens: 4,
      audios: 1,
      imagens: 1,
      desde: new Date(desde90 * 1000).toISOString(),
      parcial: false,
    });
    expect(canal.chamadas.some((c) => c.startsWith("msgs:velha"))).toBe(false);
  });

  it("para no teto de chamadas e devolve o que contou com parcial: true", async () => {
    const chats = Array.from({ length: 30 }, (_, i) => ({ id: `${i}@c.us`, ts: desde90 + 10 }));
    const msgs = Object.fromEntries(chats.map((c) => [c.id, [m(`${c.id}-1`)]]));
    const canal = canalDeMentira(chats, msgs);
    const p = await calcularPrevia(ADMIN, ORG, "todos", "sessao", 90, { canal, agora: AGORA, tetoDeChamadas: 10 });
    expect(canal.chamadas.length).toBe(10);
    expect(p.parcial).toBe(true);
    expect(p.conversas).toBe(30);
    expect(p.mensagens).toBeGreaterThan(0);
    expect(p.mensagens).toBeLessThan(30);
  });

  it("teto acabando DURANTE a lista de conversas devolve as conversas já contadas", async () => {
    // 120 conversas = 3 páginas de 50; com teto 2, a terceira página não é pedida.
    const chats = Array.from({ length: 120 }, (_, i) => ({ id: `${i}@c.us`, ts: desde90 + 10 }));
    const canal = canalDeMentira(chats, {});
    const p = await calcularPrevia(ADMIN, ORG, "todos", "sessao", 90, { canal, agora: AGORA, tetoDeChamadas: 2 });
    expect(canal.chamadas).toEqual(["chats@0", "chats@50"]);
    expect(p.parcial).toBe(true);
    expect(p.conversas).toBe(100);
    expect(p.mensagens).toBe(0);
  });

  it("escopo so_crm: 3 chats, 1 com ficha viva, conta só o que a rodada importaria", async () => {
    const canal = canalDeMentira(
      [
        { id: "5511900000001@c.us", ts: desde90 + 10 },
        { id: "5511900000002@c.us", ts: desde90 + 10 },
        { id: "5511900000003@c.us", ts: desde90 + 10 },
      ],
      {
        "5511900000001@c.us": [m("1"), m("2")],
        "5511900000002@c.us": [m("3"), m("4"), m("5")],
        "5511900000003@c.us": [m("6")],
      },
    );
    const p = await calcularPrevia(ADMIN, ORG, "so_crm", "sessao", 90, { canal, agora: AGORA });
    expect(p).toMatchObject({ conversas: 1, mensagens: 2, parcial: false });
    // Sabotagem: contar os chats sem ficha (como o `todos`) faz `conversas` dar 3.
  });

  it("o teto padrão é de 100 chamadas", () => {
    expect(TETO_DE_CHAMADAS_DA_PREVIA).toBe(100);
  });

  it("devolve mensagens e mídias dos chats recentes ocultos quando o acervo supera o teto", async () => {
    const lidRecente = "111111111111111@lid";
    const lidAntigo = "222222222222222@lid";
    const grupo = "10000@g.us";
    const recente = Math.floor(AGORA / 1000) - 10;
    const linhas = [
      { chatId: lidRecente, mensagem: m("N1", { timestamp: recente, type: "ptt" }) },
      { chatId: lidRecente, mensagem: m("N2", { timestamp: recente - 1, type: "image" }) },
      { chatId: lidRecente, mensagem: m("N3", { timestamp: recente - 2, type: "reaction" }) },
      { chatId: lidRecente, mensagem: m("", { timestamp: recente - 3 }) },
      ...Array.from({ length: 1000 }, (_, i) => ({
        chatId: grupo, mensagem: m(`G${i}`, { timestamp: recente - 4 - i }),
      })),
      { chatId: lidAntigo, mensagem: m("A1") },
    ];
    const canal = {
      ...canalDeMentira([{ id: grupo, ts: recente }], {}),
      paginaDeConversasNoAcervo: vi.fn(async (_s: string, o: { offset: number; limit: number; ordem?: "asc" | "desc" }) => {
        const ordenadas = o.ordem === "desc" ? linhas : [...linhas].reverse();
        const pagina = ordenadas.slice(o.offset, o.offset + o.limit);
        return {
          lidas: pagina.length,
          conversas: pagina.filter(({ chatId }) => chatId !== grupo).map(({ chatId, mensagem }) => ({
            chatId, ultimaEm: mensagem.timestamp, mensagens: [mensagem],
          })),
        };
      }),
    };
    const previa = await calcularPrevia(ADMIN, ORG, "todos", "sessao", 90, {
      canal, agora: AGORA, tetoDeChamadas: 2,
    });
    expect(previa).toMatchObject({ conversas: 1, mensagens: 2, audios: 1, imagens: 1, parcial: true });
    expect(canal.paginaDeConversasNoAcervo.mock.calls.map(([, { offset, ordem }]) => [offset, ordem]))
      .toEqual([[0, "desc"], [500, "desc"]]);
    expect(canal.paginaDeMensagens).not.toHaveBeenCalled();
  });

  it("soma chats da lista e do acervo sem repetir e continua depois da página curta", async () => {
    const listado = "15550000001@c.us";
    const alias = "15550000001@s.whatsapp.net";
    const oculto = "111111111111111@lid";
    const soNaLista = "15550000002@c.us";
    const ultimaEm = desde90 + 100;
    const canal = {
      ...canalDeMentira([{ id: listado, ts: ultimaEm }, { id: soNaLista, ts: ultimaEm }], {
        [soNaLista]: [m("3")],
      }),
      paginaDeConversasNoAcervo: vi.fn(async (_s: string, { offset }: { offset: number }) => {
        const todas = [
          { chatId: alias, ultimaEm, mensagens: [m(`false_${alias}_A`)] },
          { chatId: oculto, ultimaEm, mensagens: [m(`false_${oculto}_B`)] },
          { chatId: listado, ultimaEm, mensagens: [m(`false_${listado}_A`)] },
        ];
        const conversas = todas.slice(offset, offset + 1);
        return { conversas, lidas: conversas.length };
      }),
    };
    const previa = await calcularPrevia(ADMIN, ORG, "todos", "sessao", 90, { canal, agora: AGORA });
    expect(previa).toMatchObject({ conversas: 3, mensagens: 3, parcial: false });
    expect(canal.paginaDeConversasNoAcervo.mock.calls.map(([, o]) => o.offset)).toEqual([0, 1, 2, 3]);
    expect(canal.paginaDeMensagens.mock.calls.map(([, chatId]) => chatId)).toEqual([soNaLista, soNaLista]);

    const parcial = await calcularPrevia(ADMIN, ORG, "todos", "sessao", 90, {
      canal, agora: AGORA, tetoDeChamadas: 1,
    });
    expect(parcial).toMatchObject({ conversas: 1, mensagens: 1, parcial: true });
    expect(canal.paginaDeConversasNoAcervo).toHaveBeenCalledTimes(5);
  });

  it("conta no parcial do so_crm só o chat oculto que as páginas ligam a uma ficha", async () => {
    const oculto = "111111111111111@lid";
    const semFicha = "222222222222222@lid";
    const canal = {
      ...canalDeMentira([], {}),
      resolvePhoneForLid: vi.fn(async () => null),
      paginaDeConversasNoAcervo: async (_s: string, { offset }: { offset: number }) => ({
        conversas: offset === 0 ? [
          { chatId: oculto, ultimaEm: desde90 + 100, mensagens: [m("1")] },
          { chatId: semFicha, ultimaEm: desde90 + 100, mensagens: [m("2")] },
        ] : [{
          chatId: oculto, ultimaEm: desde90 + 99,
          mensagens: [m("3", { _data: { key: { remoteJidAlt: "5511900000001@c.us" } } })],
        }],
        lidas: offset === 0 ? 2 : 1,
      }),
    };
    const previa = await calcularPrevia(ADMIN, ORG, "so_crm", "sessao", 90, {
      canal, agora: AGORA, tetoDeChamadas: 2,
    });
    expect(previa).toMatchObject({ conversas: 1, mensagens: 2, parcial: true });
    expect(canal.resolvePhoneForLid).not.toHaveBeenCalled();
    expect(canal.paginaDeMensagens).not.toHaveBeenCalled();
  });

  it("com o acervo completo, confirma uma ficha que depende do telefone resolvido para o lid", async () => {
    const chatId = "111111111111111@lid";
    const canal = {
      ...canalDeMentira([], {}),
      resolvePhoneForLid: vi.fn(async () => "5511900000001"),
      paginaDeConversasNoAcervo: async (_s: string, { offset }: { offset: number }) => ({
        conversas: offset === 0 ? [{ chatId, ultimaEm: desde90 + 100, mensagens: [m("1")] }] : [],
        lidas: offset === 0 ? 1 : 0,
      }),
    };
    const previa = await calcularPrevia(ADMIN, ORG, "so_crm", "sessao", 90, { canal, agora: AGORA });
    expect(previa).toMatchObject({ conversas: 1, mensagens: 1, parcial: false });
    expect(canal.resolvePhoneForLid).toHaveBeenCalledTimes(1);
    expect(canal.paginaDeMensagens).not.toHaveBeenCalled();
  });

  it("sinaliza parcial se a descoberta atingir o prazo antes do teto de chamadas", async () => {
    let tempo = 0;
    const relogio = vi.spyOn(performance, "now").mockImplementation(() => tempo);
    try {
      const canal = {
        ...canalDeMentira([], {}),
        paginaDeConversasNoAcervo: vi.fn(async () => {
          tempo += 11_000;
          return {
            conversas: [{ chatId: "111111111111111@lid", ultimaEm: desde90 + 100, mensagens: [m("1")] }],
            lidas: 1,
          };
        }),
      };
      const previa = await calcularPrevia(ADMIN, ORG, "todos", "sessao", 90, { canal, agora: AGORA });
      expect(previa).toMatchObject({ conversas: 1, mensagens: 1, parcial: true });
      expect(canal.paginaDeConversasNoAcervo).toHaveBeenCalledTimes(8);
      expect(tempo).toBe(88_000);
    } finally {
      relogio.mockRestore();
    }
  });
});
