extension LiveBook {
    /// The switch of a box that the first caption of its photo turns on (`captionEdit` of src/CaptionField.tsx): a switch that is off prints nothing, and one the user
    /// turned off is left alone by a caption that only changes. nil where the box does not hold the photo in this layout, has no such switch (`shows: 'caption'`), or has
    /// it on. An item of a photo set has the switch its set declares.
    public func captionSwitch(of box: ExactString, holding photo: ExactString, on id: ExactString, page: PageSide?, layout: ExactString) -> ParameterAddress? {
        guard let sheet = sheet(id), sheet.isSplit == (page != nil), let state = sheet.state(page), state["definition"]?.text == layout,
              let declared = (id == coverID ? context.template.coverLayouts(in: context.template.formatID) : context.template.layouts)[layout.text],
              let saved = state["boxes"]?.record?[box]?.record, saved["photo"]?.text == photo,
              let declaration = declared.boxes[PhotoSets(of: state).set(holding: box.text) ?? box.text],
              let found = declaration.parameters.entries.first(where: { $0.value.kind == .boolean && $0.value.showsCaption }) else { return nil }
        let key = ExactString(found.key)
        return found.value.resolved(saved["params"]?.record?[key]).isTrue ? nil : ParameterAddress(sheet: id, page: page, owner: .box(box), key: key)
    }
}
