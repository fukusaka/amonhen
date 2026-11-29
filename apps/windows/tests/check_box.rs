//! windows-reactor の CheckBox のどちらでもない状態（`is_indeterminate`）。reactor の記録する runtime で、
//! チェックの状態より後に当てることを確かめる。

use windows_reactor::test::{Command, PropertyId, PropertyValue, Pump, RecordingRuntime};
use windows_reactor::*;

/// 部品に当てたチェックの状態の命令（順に）。
fn check_properties(pump: &Pump<RecordingRuntime>) -> Vec<(PropertyId, PropertyValue)> {
    pump.runtime()
        .commands()
        .iter()
        .flatten()
        .filter_map(|command| match command {
            Command::SetProperty {
                property:
                    property @ (PropertyId::CheckBoxIsChecked | PropertyId::CheckBoxIsIndeterminate),
                value,
                ..
            } => Some((*property, value.clone())),
            _ => None,
        })
        .collect()
}

#[test]
fn indeterminate_is_set_after_the_check() {
    let mut pump = Pump::new(RecordingRuntime::default());
    pump.mount_view(
        CheckBox::new()
            .is_checked(true)
            .is_indeterminate(true)
            .into(),
    )
    .unwrap();

    assert_eq!(
        check_properties(&pump),
        [
            (PropertyId::CheckBoxIsChecked, PropertyValue::Bool(true)),
            (
                PropertyId::CheckBoxIsIndeterminate,
                PropertyValue::Bool(true)
            ),
        ]
    );
}

#[test]
fn a_plain_check_sets_no_third_state() {
    let mut pump = Pump::new(RecordingRuntime::default());
    pump.mount_view(CheckBox::new().is_checked(false).into())
        .unwrap();

    assert_eq!(
        check_properties(&pump),
        [(PropertyId::CheckBoxIsChecked, PropertyValue::Bool(false))]
    );
}
