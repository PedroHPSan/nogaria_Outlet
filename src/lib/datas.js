// "Hoje" no fuso da operação (Belém), no formato do <input type="date">.
// toISOString() daria o dia em UTC: a partir das 21h, o dia seguinte.
export const hojeISO = (agora = new Date()) =>
  new Intl.DateTimeFormat("en-CA", { timeZone: "America/Belem" }).format(agora);
