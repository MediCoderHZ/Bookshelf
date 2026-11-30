/*
{
  "translatorID": "google-books",
  "label": "Google Books",
  "creator": "Bookshelf",
  "version": "1.0.0",
  "priority": 210,
  "targetDescription": "书名或 ISBN 检索 · Google Books",
  "search": "https://books.google.com/books?q={query}",
  "targets": []
}
*/

function requestURL(query) {
  const term = (query.kind === "isbn" ? "isbn:" : "intitle:") + query.text;
  return "https://www.googleapis.com/books/v1/volumes?q=" + encodeURIComponent(term) + "&printType=books&maxResults=15";
}

function doSearch(query, response) {
  const data = JSON.parse(response);
  if (data?.kind !== "books#volumes") throw "invalidResponse";
  if (!data.items && data.totalItems === 0) return [];
  if (!Array.isArray(data.items)) throw "invalidResponse";
  const seen = new Set();
  return data.items.flatMap(volume => {
    const id = clean(volume?.id), info = volume?.volumeInfo, title = clean(info?.title);
    if (!id || !title || seen.has(id)) return [];
    seen.add(id);
    const identifiers = Array.isArray(info.industryIdentifiers) ? info.industryIdentifiers : [];
    const isbn = length => identifiers.filter(item => item?.type === "ISBN_" + length)
      .map(item => normalizeISBN(item.identifier)).find(value => value?.length === length);
    return [record({
      id, title, subtitle: clean(info.subtitle),
      authors: Array.isArray(info.authors) ? info.authors.map(clean).filter(Boolean) : [],
      publisher: clean(info.publisher), publicationDate: clean(info.publishedDate),
      isbn10: isbn(10), isbn13: isbn(13),
      pageCount: Number.isSafeInteger(info.pageCount) && info.pageCount > 0 ? info.pageCount : null,
      languageCode: clean(info.language), sourceURL: "https://books.google.com/books?id=" + encodeURIComponent(id)
    })];
  });
}
