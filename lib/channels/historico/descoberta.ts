import type { WahaPayload } from "@/lib/waha/envelope";

export interface ConversaDoAcervo {
  chatId: string;
  ultimaEm: number | null;
}

export interface PaginaDaJanela {
  limit: number;
  offset: number;
  desde: number;
  /** Último segundo incluído na janela. */
  ate?: number;
}

export interface OpcoesDaPaginaDoAcervo extends PaginaDaJanela {
  ate: number;
  ordem?: "asc" | "desc";
  incluirMensagens?: boolean;
}

export interface PaginaDeConversasDoAcervo {
  conversas: Array<ConversaDoAcervo & { mensagens?: WahaPayload[] }>;
  lidas: number;
}

export interface CanalDaDescoberta {
  /** Ausente, ou retorna null, quando o canal só oferece a lista de conversas. */
  paginaDeConversasNoAcervo?(
    session: string,
    opts: OpcoesDaPaginaDoAcervo,
  ): Promise<PaginaDeConversasDoAcervo | null>;
}

export const PAGINA_DO_ACERVO = 500;

/** O mesmo número pode vir com sufixos diferentes na lista e no acervo. */
export function chaveDaConversa(chatId: string): string {
  return chatId.replace(/@s\.whatsapp\.net$/, "@c.us");
}
