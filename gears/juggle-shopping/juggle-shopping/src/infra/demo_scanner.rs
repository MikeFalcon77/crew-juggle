//! The scanner the demo uses when no OpenAI model is configured.
use crate::domain::{
    CorrectionRule, Error, ExtractedItem, ExtractedProduct, Extraction, Intelligence, Product,
    Result,
};
use async_trait::async_trait;

/// Stand-in scanner for demos and local runs without an OpenAI model.
///
/// It does not look at the photo. It returns a plausible receipt made of
/// things the crew already buys, and says so in the receipt's notes, so the
/// rest of the flow (matching the list, the ledger, notifications) still works.
pub struct DemoScanner;

const DEMO_FALLBACK: [(&str, &str, &str, i64); 3] = [
    ("Cat food", "pets", "Pet food", 449),
    ("Dish soap", "home", "Cleaning", 189),
    ("Instant noodles", "food", "Snacks", 279),
];

#[async_trait]
impl Intelligence for DemoScanner {
    fn configured(&self) -> bool {
        true
    }

    async fn receipt(
        &self,
        photos: &[Vec<u8>],
        catalog: &[Product],
        _rules: &[CorrectionRule],
    ) -> Result<Extraction> {
        if photos.is_empty() || photos.len() > 5 {
            return Err(Error::Invalid("Use 1 to 5 photos of one receipt".into()));
        }
        let picks: Vec<(String, String, String, i64)> = if catalog.is_empty() {
            DEMO_FALLBACK
                .iter()
                .map(|(n, c, s, a)| ((*n).into(), (*c).into(), (*s).into(), *a))
                .collect()
        } else {
            catalog
                .iter()
                .take(3)
                .enumerate()
                .map(|(i, p)| {
                    let price = 149 + (p.name.len() as i64 * 37 + i as i64 * 113) % 850;
                    (
                        p.name.clone(),
                        p.category.clone(),
                        p.subcategory.clone(),
                        price,
                    )
                })
                .collect()
        };
        let items: Vec<ExtractedItem> = picks
            .iter()
            .map(|(name, category, subcategory, amount)| ExtractedItem {
                name: name.clone(),
                raw_name: name.to_uppercase(),
                product_id: catalog
                    .iter()
                    .find(|p| &p.name == name)
                    .map(|p| p.id.clone()),
                variant: String::new(),
                category: category.clone(),
                subcategory: subcategory.clone(),
                quantity: 1.0,
                unit: "pc".into(),
                amount_minor: *amount,
                uncertain: false,
                translated_name: name.clone(),
            })
            .collect();
        Ok(Extraction {
            merchant: Some("Corner Market (demo scan)".into()),
            date: Some(chrono::Utc::now().date_naive().to_string()),
            currency: Some("EUR".into()),
            total_minor: Some(items.iter().map(|i| i.amount_minor).sum()),
            adjustments_minor: 0,
            restaurant: false,
            items,
            needs_review: false,
            issues: vec![
                "Demo scan: these items were not read from the photo. Set OPENAI_API_KEY and OPENAI_MODEL to scan real receipts."
                    .into(),
            ],
            time: None,
        })
    }

    async fn list(&self, text: &str, catalog: &[Product]) -> Result<Vec<ExtractedProduct>> {
        let items: Vec<ExtractedProduct> = list_entries(text, catalog)
            .into_iter()
            .take(100)
            .map(|entry| {
                let known = |name: &str| catalog.iter().find(|p| p.name.eq_ignore_ascii_case(name));
                // A product the crew already has keeps its whole name ("7 Up", "Vitamin C 1000").
                let (name, quantity) = match known(&entry) {
                    Some(_) => (entry.clone(), "1".into()),
                    None => split_quantity(&entry),
                };
                let known = known(&name);
                ExtractedProduct {
                    name: known.map_or_else(|| name.clone(), |p| p.name.clone()),
                    product_id: known.map(|p| p.id.clone()),
                    category: known.map_or_else(|| "other".into(), |p| p.category.clone()),
                    subcategory: known
                        .map_or_else(|| "Uncategorized".into(), |p| p.subcategory.clone()),
                    quantity,
                    variant: String::new(),
                    original_name: name,
                }
            })
            .collect();
        if items.is_empty() {
            return Err(Error::Model("Write a few items separated by commas".into()));
        }
        Ok(items)
    }
}

/// The pasted text as one entry per item: commas, semicolons, new lines and the word "and"
/// separate items ("oat milk 2, cat food and bread" is three). A plain stand-in for the model,
/// so "salt and pepper" also becomes two items, unless the crew already has a product by that
/// whole name ("Mac and cheese").
fn list_entries(text: &str, catalog: &[Product]) -> Vec<String> {
    text.split([',', '\n', ';'])
        .flat_map(|part| {
            let words: Vec<&str> = part.split_whitespace().collect();
            let whole = words.join(" ");
            if catalog.iter().any(|p| p.name.eq_ignore_ascii_case(&whole)) {
                return vec![whole];
            }
            words
                .split(|w| w.eq_ignore_ascii_case("and"))
                .map(|chunk| chunk.join(" "))
                .collect::<Vec<_>>()
        })
        .filter(|entry| !entry.is_empty())
        .collect()
}

/// Words that measure an amount: "1 kg flour", "2 packs batteries".
const UNITS: [&str; 18] = [
    "kg", "g", "l", "ml", "pc", "pcs", "pack", "packs", "bottle", "bottles", "can", "cans", "box",
    "boxes", "bag", "bags", "jar", "jars",
];

/// A plain amount: digits with at most one decimal point, more than 0 and at most 1000
/// (so "inf", "1e3" and "+3" are words, not amounts).
fn is_amount(word: &str) -> bool {
    let digits = word.bytes().filter(u8::is_ascii_digit).count();
    let points = word.bytes().filter(|b| *b == b'.').count();
    digits > 0
        && digits + points == word.len()
        && points <= 1
        && word.parse::<f64>().is_ok_and(|n| n > 0.0 && n <= 1000.0)
}

/// Splits a quantity off an entry: a number in front ("2 packs of AA batteries", "1 kg flour",
/// "3 x lemons", "3 lemons") or at the end ("Apples 6"). Without one the quantity is "1".
fn split_quantity(entry: &str) -> (String, String) {
    let words: Vec<&str> = entry.split_whitespace().collect();
    if words.len() > 1 && is_amount(words[0]) {
        let unit = words[1];
        // "2 packs of batteries": the unit belongs to the quantity (a short word only, the
        // quantity has a length limit).
        if words.len() > 3 && words[2].eq_ignore_ascii_case("of") && unit.chars().count() <= 20 {
            return (words[3..].join(" "), words[..2].join(" "));
        }
        if words.len() > 2 && UNITS.iter().any(|u| u.eq_ignore_ascii_case(unit)) {
            return (words[2..].join(" "), words[..2].join(" "));
        }
        if words.len() > 2 && (unit.eq_ignore_ascii_case("x") || unit == "×") {
            return (words[2..].join(" "), words[0].to_string());
        }
        return (words[1..].join(" "), words[0].to_string());
    }
    if words.len() > 1 && is_amount(words[words.len() - 1]) {
        return (
            words[..words.len() - 1].join(" "),
            words[words.len() - 1].to_string(),
        );
    }
    (words.join(" "), "1".into())
}

#[cfg(test)]
#[path = "demo_scanner_tests.rs"]
mod demo_scanner_tests;
