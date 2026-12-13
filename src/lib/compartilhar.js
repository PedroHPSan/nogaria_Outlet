// Compartilhamento de arquivos/texto no celular (Web Share) com fallback.
// Web Share com arquivos: iOS Safari 15+ e Android Chrome. Desktop → download.
export const podeCompartilharArquivo = (file) =>
  typeof navigator !== "undefined" && !!navigator.canShare && navigator.canShare({ files: [file] });

export function baixarArquivo(blob, nome) {
  const url = URL.createObjectURL(blob);
  const a = document.createElement("a");
  a.href = url; a.download = nome;
  document.body.appendChild(a); a.click(); a.remove();
  setTimeout(() => URL.revokeObjectURL(url), 10000);
}

// Retorna "compartilhado" | "baixado" | "cancelado".
export async function compartilharArquivo(blob, nome, { titulo, texto } = {}) {
  const file = new File([blob], nome, { type: blob.type || "application/pdf" });
  if (podeCompartilharArquivo(file)) {
    try {
      await navigator.share({ files: [file], title: titulo, text: texto });
      return "compartilhado";
    } catch (e) {
      if (e?.name === "AbortError") return "cancelado";
    }
  }
  baixarArquivo(blob, nome);
  return "baixado";
}

export async function compartilharTexto(texto, titulo) {
  if (typeof navigator !== "undefined" && navigator.share) {
    try { await navigator.share({ title: titulo, text: texto }); return "compartilhado"; }
    catch (e) { if (e?.name === "AbortError") return "cancelado"; }
  }
  await navigator.clipboard?.writeText(texto);
  return "copiado";
}

// Vários arquivos de uma vez (carrossel): Web Share quando suportado; senão baixa um a um.
export async function compartilharArquivos(arquivos, { titulo, texto } = {}) {
  const files = arquivos.map(({ blob, nome }) => new File([blob], nome, { type: blob.type }));
  if (typeof navigator !== "undefined" && navigator.canShare?.({ files })) {
    try { await navigator.share({ files, title: titulo, text: texto }); return "compartilhado"; }
    catch (e) { if (e?.name === "AbortError") return "cancelado"; }
  }
  arquivos.forEach(({ blob, nome }, i) => setTimeout(() => baixarArquivo(blob, nome), i * 300));
  return "baixado";
}

// iPhone/iPad: todo navegador no iOS é WebKit (Chrome e Safari iguais). O iPadOS se diz "Macintosh",
// então a tela de toque é o que denuncia. nav é injetável para o teste.
export function ehIOS(nav = typeof navigator !== "undefined" ? navigator : null) {
  if (!nav) return false;
  const ua = nav.userAgent || "";
  return /iPad|iPhone|iPod/.test(ua) || (/Macintosh/.test(ua) && (nav.maxTouchPoints || 0) > 1);
}

// iPhone/iPad: print() num iframe oculto não abre nada (nem erro). Abre o HTML numa aba nova e imprime
// lá; se o print não vier, a aba fica aberta para Compartilhar → Imprimir. Tem de rodar AINDA dentro do
// toque no botão (nada assíncrono antes), senão o iOS bloqueia a aba. Devolve "nova-aba" | "bloqueado".
export function imprimirEmAbaNova(html, janela = typeof window !== "undefined" ? window : null, { atraso = 400 } = {}) {
  const aba = janela?.open?.("", "_blank");
  if (!aba) return "bloqueado";
  aba.document.open();
  aba.document.write(html);
  aba.document.close();
  const disparar = () => { try { aba.focus(); aba.print(); } catch { /* sem print: a aba fica para Compartilhar */ } };
  // Folga para o WebKit terminar o layout (fotos/QR já são dataURI) antes do print.
  if (aba.document.readyState === "complete") setTimeout(disparar, atraso);
  else aba.addEventListener("load", () => setTimeout(disparar, atraso), { once: true });
  return "nova-aba";
}
