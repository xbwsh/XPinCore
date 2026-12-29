use idevice::{
    IdeviceService,
    lockdown::LockdownClient,
    usbmuxd::{UsbmuxdAddr, UsbmuxdDevice},
};
use serde_json::{Value, json};
use std::time::Duration;
use tokio::time::timeout;

// A manual search may ask an existing mux transport for its public ProductType.
// Never start a trusted session, pair, or contact a Bonjour address for a label.
pub async fn model(device: &UsbmuxdDevice, label: &str) -> Option<String> {
    let provider = device.to_provider(UsbmuxdAddr::default(), label);
    timeout(Duration::from_millis(900), async {
        product_type(LockdownClient::connect(&provider).await.ok()?).await
    })
    .await
    .ok()
    .flatten()
}

async fn product_type(mut client: LockdownClient) -> Option<String> {
    client
        .get_value(Some("ProductType"), None)
        .await
        .ok()?
        .into_string()
}

pub fn row(id: &str, model: Option<String>) -> Value {
    let transport = if id.starts_with("wifi:") {
        "Wi-Fi"
    } else {
        "USB"
    };
    let code = model.filter(|s| {
        s.strip_prefix("iPhone")
            .or_else(|| s.strip_prefix("iPad"))
            .and_then(|v| v.split_once(','))
            .is_some_and(|(a, b)| {
                [a, b].iter().all(|s| !s.is_empty() && s.bytes().all(|c| c.is_ascii_digit()))
            })
    });
    json!({"id": id, "state": "device", "model": code.as_deref().unwrap_or("iPhone"),
           "modelCode": code, "platform": "iPhone", "transport": transport})
}

#[tokio::test]
async fn manual_listing_reads_only_product_type_and_tolerates_denial() {
    use tokio::io::{AsyncReadExt, AsyncWriteExt, duplex};

    for (key, value, expected) in [
        ("Value", "iPhone19,2", Some("iPhone19,2")),
        ("Error", "PasswordProtected", None),
    ] {
        let (host, mut phone) = duplex(4096);
        let client = LockdownClient::new(idevice::Idevice::new(Box::new(host), "test"));
        let reply = async {
            let len = phone.read_u32().await.unwrap();
            let mut request = vec![0; len as usize];
            phone.read_exact(&mut request).await.unwrap();
            let fields: plist::Dictionary = plist::from_bytes(&request).unwrap();
            assert_eq!(fields["Request"].as_string(), Some("GetValue"));
            assert_eq!(fields["Key"].as_string(), Some("ProductType"));
            let mut response = plist::Dictionary::new();
            response.insert(key.into(), value.into());
            let mut bytes = Vec::new();
            plist::to_writer_xml(&mut bytes, &response).unwrap();
            phone.write_u32(bytes.len() as u32).await.unwrap();
            phone.write_all(&bytes).await.unwrap();
            assert_eq!(phone.read_u8().await.unwrap_err().kind(), std::io::ErrorKind::UnexpectedEof);
        };
        let (code, ()) = tokio::join!(product_type(client), reply);
        assert_eq!(code.as_deref(), expected);
        assert_eq!(row("wifi:A", code)["model"], expected.unwrap_or("iPhone"));
    }
}

#[test]
fn listing_keeps_the_transport_when_the_model_is_missing() {
    for model in [None, Some("iPhone".into()), Some("iPhone bad,1".into())] {
        let phone = row("wifi:A", model);
        assert_eq!(phone["id"], "wifi:A");
        assert_eq!(phone["transport"], "Wi-Fi");
        assert_eq!(phone["model"], "iPhone");
        assert!(phone["modelCode"].is_null());
    }
    let phone = row("A", Some("iPhone19,7".into()));
    assert_eq!(phone["modelCode"], "iPhone19,7");
    assert_eq!(phone["transport"], "USB");
    assert_eq!(row("wifi:B", Some("iPad13,1".into()))["model"], "iPad13,1");
}
