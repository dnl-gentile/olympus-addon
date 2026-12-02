local _, ns = ...
local L = ns.L
L.COUNCIL_BULLETIN = "Council Bulletin"
L.COUNCIL_URGENT = "Urgent Council Message"
L.COUNCIL_EDICT = "Council Edict"
L.COUNCIL_NEWS = "News"
L.COUNCIL_EVENTS = "High Council Events"
L.COUNCIL_NO_URGENT = "No urgent message is active."
L.COUNCIL_NO_EDICT = "No edict is active."
L.COUNCIL_NO_NEWS = "No news or upcoming events."
L.COUNCIL_POST_HINT = "Start your decree with [Urgent] or [News] followed by a space to post to that bulletin card."
if GetLocale and GetLocale() == "ptBR" then
	L.COUNCIL_BULLETIN = "Boletim do Conselho"
	L.COUNCIL_URGENT = "Aviso urgente do Conselho"
	L.COUNCIL_EDICT = "Edito do Conselho"
	L.COUNCIL_NEWS = "Notícias"
	L.COUNCIL_EVENTS = "Eventos do High Council"
	L.COUNCIL_NO_URGENT = "Nenhum aviso urgente ativo."
	L.COUNCIL_NO_EDICT = "Nenhum edito ativo."
	L.COUNCIL_NO_NEWS = "Nenhuma notícia ou evento previsto."
	L.COUNCIL_POST_HINT = "Comece o decreto com [Urgent] ou [News] seguido de um espaço para publicá-lo no cartão correspondente do boletim."
end
