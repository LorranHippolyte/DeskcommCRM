/**
 * Leitura do acervo no cliente do WAHA (importador de histórico, #999).
 * Fixture anonimizada no formato medido no WAHA 2026.7.2 (NOWEB).
 */
import { readFileSync } from "node:fs";
import { setTimeout as esperar } from "node:timers/promises";
import { afterEach, beforeEach, describe, expect, it, vi } from "vitest";
import { WahaClient } from "@/lib/waha/client";

const fx = JSON.parse(readFileSync("lib/waha/__fixtures__/acervo-noweb-2026.7.2.json", "utf8")) as {
  chats: unknown[];
  messages: Record<string, Array<Record<string, unknown>>>;
  midia: { disponivel: unknown; expirada: unknown };
};

const base = "http://canal.test";
let urls: string[] = [];
let headers: Array<string | string[] | undefined> = [];
let forcarStatus: number | null = null;
/** Corpo 200 que NÃO é lista: o canal respondeu, mas não o que o paginador espera. */
let corpoForcado: string | null = null;
let midia: unknown = fx.midia.disponivel;
let mensagensExtras: unknown[] = [];
/** Atraso da resposta de mídia, para medir o teto do download. */
let atrasoDaMidia = 0;
/** Manda o cabeçalho e o começo do corpo já, e o resto só depois do atraso. */
let corpoPelaMetade = false;

// A resposta usa o AbortSignal entregue pelo cliente, inclusive durante a leitura do corpo.
async function canalFalso(url: string | URL, init?: RequestInit): Promise<Response> {
  const u = new URL(url);
  urls.push(u.pathname + u.search);
  headers.push(new Headers(init?.headers).get("x-api-key") ?? undefined);
  if (forcarStatus) return Response.json({}, { status: forcarStatus });
  if (corpoForcado !== null) return new Response(corpoForcado);
  if (u.pathname === "/api/s1/chats") return Response.json(fx.chats);
  const m = u.pathname.match(/^\/api\/s1\/chats\/([^/]+)\/messages$/);
  if (m) return Response.json([...(fx.messages[decodeURIComponent(m[1] ?? "")] ?? []), ...mensagensExtras]);
  if (/^\/api\/s1\/chats\/[^/]+\/messages\/[^/]+$/.test(u.pathname)) {
    const signal = init?.signal ?? undefined;
    if (atrasoDaMidia > 0 && corpoPelaMetade) {
      const bytes = new TextEncoder();
      return new Response(new ReadableStream({
        async start(controller) {
          controller.enqueue(bytes.encode('{"media":'));
          try {
            await esperar(atrasoDaMidia, undefined, { signal });
            controller.enqueue(bytes.encode(JSON.stringify(midia) + "}"));
            controller.close();
          } catch (erro) {
            controller.error(erro);
          }
        },
      }));
    }
    if (atrasoDaMidia > 0) await esperar(atrasoDaMidia, undefined, { signal });
    return Response.json(midia);
  }
  return Response.json({}, { status: 404 });
}

beforeEach(() => {
  urls = [];
  headers = [];
  forcarStatus = null;
  corpoForcado = null;
  midia = fx.midia.disponivel;
  mensagensExtras = [];
  atrasoDaMidia = 0;
  corpoPelaMetade = false;
  vi.stubGlobal("fetch", canalFalso);
});
afterEach(() => vi.unstubAllGlobals());

const novo = () => new WahaClient(base, "chave");

describe("listarConversas", () => {
  it("pagina por offset, lê id string e id._serialized, e exclui grupo e status", async () => {
    const r = await novo().listarConversas("s1", { limit: 50, offset: 100 });
    // Ordem ESTÁVEL por id: o cursor da importação é uma posição nesta lista, e a ordem
    // padrão (por última mensagem) muda a cada mensagem nova, pulando conversa.
    expect(urls[0]).toBe("/api/s1/chats?limit=50&offset=100&sortBy=id&sortOrder=asc");
    expect(headers[0]).toBe("chave");
    expect(r).toEqual([
      { chatId: "5511900000001@s.whatsapp.net", ultimaEm: 1760000300 },
      { chatId: "111111111111111@lid", ultimaEm: 1760000500 },
    ]);
  });

  it("status diferente de 200 vira waha_chats_<status>", async () => {
    forcarStatus = 502;
    await expect(novo().listarConversas("s1", { limit: 1, offset: 0 })).rejects.toThrow("waha_chats_502");
  });

  it.each(["{}", '{"error":"x"}', "null", "lixo"])(
    "200 que não é lista vira waha_chats_invalido (%s), não lista vazia",
    async (corpo) => {
      corpoForcado = corpo;
      await expect(novo().listarConversas("s1", { limit: 1, offset: 0 })).rejects.toThrow("waha_chats_invalido");
    },
  );
});

describe("paginaDeConversas", () => {
  it("diz quantas leu do canal e a posição de cada 1:1, mesmo com grupo e status no meio", async () => {
    const r = await novo().paginaDeConversas("s1", { limit: 4, offset: 10 });
    expect(r.lidas).toBe(4);
    expect(r.conversas).toEqual([
      { chatId: "5511900000001@s.whatsapp.net", ultimaEm: 1760000300, posicao: 10 },
      { chatId: "111111111111111@lid", ultimaEm: 1760000500, posicao: 11 },
    ]);
  });

  it("página só de grupo: nenhuma conversa, mas lidas > 0 (não é o fim)", async () => {
    corpoForcado = JSON.stringify([
      { id: "120363000000000001@g.us" },
      { id: "status@broadcast" },
      { id: "10000@broadcast" },
      { id: "10000@newsletter" },
    ]);
    const r = await novo().paginaDeConversas("s1", { limit: 2, offset: 0 });
    expect(r).toEqual({ conversas: [], lidas: 4 });
  });
});

describe("paginaDeConversasNoAcervo", () => {
  const janela = { limit: 500, offset: 498, desde: 100, ate: 200 };
  it("pede a janela fechada sem mídia e lê o chat do id, incluindo ids com participante", async () => {
    corpoForcado = JSON.stringify([
      { id: "true_111111111111111@lid_A", from: "15550000001@c.us", timestamp: 150 },
      { id: "false_111111111111111@lid_B_15550000001@c.us", timestamp: 200 },
      { id: "false_15550000002@c.us_C", timestamp: 100 },
      { id: "false_10000@g.us_D_15550000001@c.us", timestamp: 170 },
      { id: "false_status@broadcast_E", timestamp: 170 },
      { id: "false_10000@broadcast_F", timestamp: 170 },
      { id: "false_10000@newsletter_G", timestamp: 170 },
      { id: "false_222222222222222@lid_H", timestamp: 99 },
      { id: "false_333333333333333@lid_I", timestamp: 201 },
    ]);
    expect(await novo().paginaDeConversasNoAcervo("s1", janela)).toEqual({
      conversas: [
        { chatId: "111111111111111@lid", ultimaEm: 200 },
        { chatId: "15550000002@c.us", ultimaEm: 100 },
      ],
      lidas: 9,
    });
    const url = new URL(urls[0]!, "http://x");
    expect(url.pathname).toBe("/api/s1/chats/all/messages");
    expect(Object.fromEntries(url.searchParams)).toEqual({
      limit: "500", offset: "498", "filter.timestamp.gte": "100", "filter.timestamp.lte": "200",
      downloadMedia: "false", sortBy: "timestamp", sortOrder: "asc",
    });
  });

  it.each([400, 404, 422])("resposta %i sinaliza engine sem suporte à busca", async (status) => {
    forcarStatus = status;
    await expect(novo().paginaDeConversasNoAcervo("s1", janela)).resolves.toBeNull();
  });

  it("entrega à prévia as mensagens individuais válidas, em ordem descendente no canal", async () => {
    const chatId = "111111111111111@lid";
    const imagem = { id: `false_${chatId}_A`, timestamp: 200, type: "image" };
    const audio = { id: `true_${chatId}_B`, timestamp: 199, type: "ptt" };
    corpoForcado = JSON.stringify([
      imagem, audio,
      { id: `true_${chatId}_C`, timestamp: 198, body: 42 },
      { id: `false_10000@g.us_A_${chatId}`, timestamp: 197, type: "image" },
      { id: "false_status@broadcast_A", timestamp: 196 },
      { id: "false_10000@broadcast_A", timestamp: 195 },
      { id: "false_10000@newsletter_A", timestamp: 194 },
      { id: `true_${chatId}_D`, timestamp: 201 },
      { id: `false_${chatId}_E`, timestamp: 99 },
      { timestamp: 180 },
    ]);
    expect(await novo().paginaDeConversasNoAcervo("s1", { ...janela, ordem: "desc", incluirMensagens: true }))
      .toEqual({ conversas: [{ chatId, ultimaEm: 200, mensagens: [imagem, audio] }], lidas: 10 });
    expect(urls[0]).toContain("sortOrder=desc");
  });

  it("distingue falha de servidor e resposta inválida do fim da busca", async () => {
    forcarStatus = 503;
    await expect(novo().paginaDeConversasNoAcervo("s1", janela)).rejects.toThrow("waha_messages_503");
    forcarStatus = null;
    corpoForcado = "{}";
    await expect(novo().paginaDeConversasNoAcervo("s1", janela)).rejects.toThrow("waha_messages_invalido");
  });
});

describe("listarMensagens", () => {
  it("pede sem mídia, do mais antigo ao mais novo, filtrando por data no servidor", async () => {
    const r = await novo().listarMensagens("s1", "5511900000001@s.whatsapp.net", { limit: 20, offset: 0, desde: 0 });
    const u = new URL(urls[0] ?? "", "http://x");
    expect(u.pathname).toBe("/api/s1/chats/5511900000001%40s.whatsapp.net/messages");
    expect(u.searchParams.get("downloadMedia")).toBe("false");
    expect(u.searchParams.get("sortBy")).toBe("timestamp");
    expect(u.searchParams.get("sortOrder")).toBe("asc");
    expect(u.searchParams.get("filter.timestamp.gte")).toBe("0");
    expect(u.searchParams.get("limit")).toBe("20");
    expect(r.map((m) => m.id)).toEqual([
      "false_222222222222222@lid_AAA001",
      "true_222222222222222@lid_AAA002",
      "false_5511900000001@s.whatsapp.net_AAA003",
      "false_222222222222222@lid_AAA004",
    ]);
    expect(r[1]?.fromMe).toBe(true);
    expect(r[2]?.hasMedia).toBe(true);
  });

  it("filtra timestamp >= desde também localmente", async () => {
    const r = await novo().listarMensagens("s1", "5511900000001@s.whatsapp.net", {
      limit: 20,
      offset: 0,
      desde: 1760000300,
    });
    expect(r.map((m) => m.timestamp)).toEqual([1760000300, 1760000400]);
  });

  it("fecha também a leitura por chat, mantendo a quantidade bruta para o offset", async () => {
    const r = await novo().paginaDeMensagens("s1", "5511900000001@s.whatsapp.net", {
      limit: 20, offset: 0, desde: 1760000300, ate: 1760000300,
    });
    expect(urls[0]).toContain("filter.timestamp.lte=1760000300");
    expect(r.lidas).toBe(4);
    expect(r.mensagens.map((m) => m.timestamp)).toEqual([1760000300]);
  });

  it("preserva remoteJidAlt do chat @lid", async () => {
    const r = await novo().listarMensagens("s1", "111111111111111@lid", { limit: 20, offset: 0, desde: 0 });
    expect(r).toHaveLength(2);
    expect(r[0]?._data?.key?.remoteJidAlt).toBe("5511900000002@s.whatsapp.net");
  });

  it("descarta item que o schema recusa sem derrubar a lista", async () => {
    mensagensExtras = [{ id: "x", timestamp: 1760000999, body: 42 }, "lixo", null];
    const r = await novo().listarMensagens("s1", "111111111111111@lid", { limit: 20, offset: 0, desde: 0 });
    expect(r).toHaveLength(2);
  });

  it("status diferente de 200 vira waha_messages_<status>", async () => {
    forcarStatus = 500;
    await expect(novo().listarMensagens("s1", "a@lid", { limit: 1, offset: 0, desde: 0 })).rejects.toThrow(
      "waha_messages_500",
    );
  });

  it.each(["{}", '{"error":"x"}', "null", "lixo"])(
    "200 que não é lista vira waha_messages_invalido (%s), não fim da conversa",
    async (corpo) => {
      corpoForcado = corpo;
      await expect(novo().listarMensagens("s1", "a@lid", { limit: 1, offset: 0, desde: 0 })).rejects.toThrow(
        "waha_messages_invalido",
      );
    },
  );
});

describe("paginaDeMensagens", () => {
  it("lidas conta o que o canal devolveu, inclusive o que o schema recusou", async () => {
    mensagensExtras = [{ id: "x", timestamp: 1760000999, body: 42 }, "lixo", null];
    const r = await novo().paginaDeMensagens("s1", "111111111111111@lid", { limit: 20, offset: 0, desde: 0 });
    expect(r.mensagens).toHaveLength(2);
    expect(r.lidas).toBe(5);
  });

  it("página toda recusada pelo schema: nenhuma mensagem, mas lidas > 0 (não é o fim)", async () => {
    corpoForcado = JSON.stringify([{ id: "x", timestamp: 1, body: 42 }, "lixo"]);
    const r = await novo().paginaDeMensagens("s1", "a@lid", { limit: 2, offset: 0, desde: 0 });
    expect(r).toEqual({ mensagens: [], lidas: 2 });
  });

  it("fim da conversa: lista vazia, lidas 0", async () => {
    corpoForcado = "[]";
    expect(await novo().paginaDeMensagens("s1", "a@lid", { limit: 2, offset: 0, desde: 0 })).toEqual({
      mensagens: [],
      lidas: 0,
    });
  });
});

describe("baixarMidiaDaMensagem", () => {
  it("devolve a url quando o arquivo está disponível", async () => {
    const r = await novo().baixarMidiaDaMensagem(
      "s1",
      "5511900000001@s.whatsapp.net",
      "false_5511900000001@s.whatsapp.net_AAA003",
    );
    expect(urls[0]).toContain("downloadMedia=true");
    expect(r).toEqual({ url: "http://waha.test/api/files/AAA003.jpeg", erro: false });
  });

  it("devolve { url: null, erro: true } quando vem media.error", async () => {
    midia = fx.midia.expirada;
    const r = await novo().baixarMidiaDaMensagem(
      "s1",
      "5511900000001@s.whatsapp.net",
      "false_222222222222222@lid_AAA004",
    );
    expect(r).toEqual({ url: null, erro: true });
  });

  it("status diferente de 200 vira waha_media_<status>", async () => {
    forcarStatus = 404;
    await expect(novo().baixarMidiaDaMensagem("s1", "a@lid", "m")).rejects.toThrow("waha_media_404");
  });

  it("respeita o teto de tempo pedido por quem chama (o prazo da rodada)", async () => {
    atrasoDaMidia = 2_000;
    const inicio = Date.now();
    await expect(novo().baixarMidiaDaMensagem("s1", "a@lid", "m", { tetoMs: 100 })).rejects.toThrow("waha_timeout");
    expect(Date.now() - inicio).toBeLessThan(1_500);
  });

  it("estouro do teto durante a leitura do corpo é tempo esgotado, não 'sem URL'", async () => {
    atrasoDaMidia = 2_000;
    corpoPelaMetade = true;
    await expect(novo().baixarMidiaDaMensagem("s1", "a@lid", "m", { tetoMs: 200 })).rejects.toThrow("waha_timeout");
  });
});
