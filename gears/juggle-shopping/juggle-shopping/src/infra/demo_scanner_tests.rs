use super::*;

fn product(id: &str, name: &str) -> Product {
    Product {
        id: id.into(),
        name: name.into(),
        category: "food".into(),
        subcategory: "Drinks".into(),
        aliases: vec![],
        variant: String::new(),
        revision: 1,
        classified: false,
        category_override: false,
    }
}

#[test]
fn the_word_and_separates_items() {
    assert_eq!(
        list_entries("Oat milk 2, cat food and something for movie night", &[]),
        ["Oat milk 2", "cat food", "something for movie night"]
    );
    assert_eq!(
        list_entries("bread\nmilk; eggs AND butter", &[]),
        ["bread", "milk", "eggs", "butter"]
    );
    assert!(list_entries(" , and ,\n", &[]).is_empty());
}

#[test]
fn a_known_product_keeps_its_whole_name() {
    let catalog = [product("p1", "Mac and cheese")];
    assert_eq!(
        list_entries("mac and cheese, bread and milk", &catalog),
        ["mac and cheese", "bread", "milk"]
    );
}

#[test]
fn quantities_come_off_the_front_or_the_end() {
    assert_eq!(split_quantity("Apples 6"), ("Apples".into(), "6".into()));
    assert_eq!(split_quantity("3 lemons"), ("lemons".into(), "3".into()));
    assert_eq!(
        split_quantity("2 packs of AA batteries"),
        ("AA batteries".into(), "2 packs".into())
    );
    assert_eq!(
        split_quantity("Oat milk 1.5"),
        ("Oat milk".into(), "1.5".into())
    );
    assert_eq!(
        split_quantity("1 kg flour"),
        ("flour".into(), "1 kg".into())
    );
    assert_eq!(
        split_quantity("500 G butter"),
        ("butter".into(), "500 G".into())
    );
    assert_eq!(split_quantity("3 x lemons"), ("lemons".into(), "3".into()));
}

#[test]
fn entries_without_a_number_count_as_one() {
    assert_eq!(split_quantity("cat food"), ("cat food".into(), "1".into()));
    assert_eq!(split_quantity("7"), ("7".into(), "1".into()));
    assert_eq!(split_quantity("0 apples"), ("0 apples".into(), "1".into()));
}

#[test]
fn only_plain_numbers_are_amounts() {
    for word in [
        "inf", "Infinity", "NaN", "1e3", "+3", "-2", "1.2.3", "5000", ".",
    ] {
        assert!(!is_amount(word), "{word}");
    }
    for word in ["1", "2.5", ".5", "1000"] {
        assert!(is_amount(word), "{word}");
    }
    assert_eq!(
        split_quantity("inf apples"),
        ("inf apples".into(), "1".into())
    );
}

#[test]
fn a_long_word_before_of_stays_in_the_name() {
    let entry = "2 extraordinarilylongunitword of tea";
    assert_eq!(
        split_quantity(entry),
        ("extraordinarilylongunitword of tea".into(), "2".into())
    );
}

#[tokio::test]
async fn imports_keep_the_quantity_out_of_the_original_name() {
    let catalog = [product("p1", "Lemons")];
    let items = DemoScanner.list("3 lemons", &catalog).await.unwrap();
    assert_eq!(items[0].name, "Lemons");
    assert_eq!(items[0].product_id.as_deref(), Some("p1"));
    assert_eq!(items[0].quantity, "3");
    assert_eq!(items[0].original_name, "lemons");
}

#[tokio::test]
async fn classifying_catalog_names_does_not_rename_them() {
    // The background pass sends unclassified product names through the scanner.
    let catalog = [
        product("p1", "7 Up"),
        product("p2", "Vitamin C 1000"),
        product("p3", "Mac and cheese"),
    ];
    let items = DemoScanner
        .list("7 Up\nVitamin C 1000\nMac and cheese", &catalog)
        .await
        .unwrap();
    let got: Vec<_> = items
        .iter()
        .map(|i| (i.name.as_str(), i.product_id.as_deref()))
        .collect();
    assert_eq!(
        got,
        [
            ("7 Up", Some("p1")),
            ("Vitamin C 1000", Some("p2")),
            ("Mac and cheese", Some("p3")),
        ]
    );
}
