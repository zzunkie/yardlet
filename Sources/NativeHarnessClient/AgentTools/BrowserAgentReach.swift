import Foundation

extension BrowserAgentTools {
    static let describeElement = """
        const describe = e => {
          const name = (e.getAttribute('aria-label') || e.placeholder || e.textContent || '').replace(/\\s+/g, ' ').trim();
          const words = ['id', 'role', 'class'].filter(k => e.getAttribute(k)).slice(0, 2)
            .map(k => ' ' + k + '="' + e.getAttribute(k).trim().slice(0, 60) + '"').join('');
          return '<' + e.localName + words + '>' + (name ? ' “' + name.slice(0, 60) + (name.length > 60 ? '…' : '') + '”' : '');
        };
        """

    static let coverFunction = """
        function(x, y) {
          \(describeElement)
          const around = start => {
            const found = new Set([start]);
            for (const node of found) {
              for (const next of [node.assignedSlot, node.parentNode, node.host]) if (next && next.nodeType) found.add(next);
            }
            return found;
          };
          const controls = 'a[href], button, label, summary, [role=button], [role=link], [role=checkbox], [role=switch], [role=radio], '
            + '[role=tab], [role=option], [role=menuitem], [role=combobox]';
          const belongs = (hit, target) => {
            const overHit = around(hit), overTarget = around(target);
            if (overHit.has(target) || overTarget.has(hit)) return true;
            for (const label of target.labels || []) if (overHit.has(label)) return true;
            for (const node of overHit) if (node.localName === 'label' && node.control && overTarget.has(node.control)) return true;
            for (const node of overTarget) if (node.localName === 'label' && node.control && overHit.has(node.control)) return true;
            for (const node of overTarget) if (node.nodeType === 1 && node.matches(controls)) return overHit.has(node);
            return false;
          };
          const cover = (target, x, y) => {
            const page = target.ownerDocument, view = page.defaultView;
            let hit = page.elementFromPoint(x, y);
            while (hit && hit.shadowRoot) {
              const inner = hit.shadowRoot.elementFromPoint(x, y);
              if (!inner || inner === hit || !around(inner).has(hit)) break;
              hit = inner;
            }
            if (hit) return belongs(hit, target) ? null : describe(hit);
            return x < 0 || y < 0 || x >= view.innerWidth || y >= view.innerHeight ? '' : null;
          };
          const target = this.nodeType === 1 ? this : this.parentElement;
          if (!target || !target.ownerDocument.defaultView) return null;
          const frames = [];
          for (let view = target.ownerDocument.defaultView; view;) {
            let frame = null;
            try { frame = view.frameElement; } catch (error) {}
            if (!frame) break;
            frames.unshift(frame);
            view = frame.ownerDocument.defaultView;
          }
          const steps = [];
          for (const frame of frames) {
            steps.push([frame, x, y]);
            const box = frame.getBoundingClientRect(), style = getComputedStyle(frame);
            x -= box.left + frame.clientLeft + (parseFloat(style.paddingLeft) || 0);
            y -= box.top + frame.clientTop + (parseFloat(style.paddingTop) || 0);
          }
          steps.push([target, x, y]);
          const boxes = Array.from(target.getClientRects());
          if (!boxes.some(b => x >= b.left - 1 && x <= b.right + 1 && y >= b.top - 1 && y <= b.bottom + 1)) return null;
          for (const [element, left, top] of steps) {
            const found = cover(element, left, top);
            if (found !== null) return { cover: found };
          }
          return null;
        }
        """

    static let fieldFunction = """
        function() {
          \(VaultPageScripts.passwordFieldTests)
          \(describeElement)
          const untyped = ['button', 'checkbox', 'color', 'file', 'hidden', 'image', 'radio', 'range', 'reset', 'submit'];
          const isField = e => e instanceof HTMLTextAreaElement || (e instanceof HTMLInputElement && !untyped.includes(e.type));
          const isEditable = e => isField(e) ? !e.readOnly && !e.disabled : e.isContentEditable === true;
          const focused = () => {
            const root = this.getRootNode();
            let element = root.activeElement || this.ownerDocument.activeElement;
            while (element && element.shadowRoot && element.shadowRoot.activeElement) element = element.shadowRoot.activeElement;
            return element;
          };
          const holds = (element, target) => element === target || (!!element && target.isConnected
            && target.isContentEditable === true && element.isContentEditable === true && element.contains(target));
          const take = target => {
            if (isField(target)) {
              target.select();
              return isPasswordField(target) || looksLikeCodeField(target) ? 'signIn' : 'field';
            }
            const range = document.createRange();
            range.selectNodeContents(target);
            const selection = window.getSelection();
            selection.removeAllRanges();
            selection.addRange(range);
            return 'editable';
          };
          let target = this;
          for (let turn = 0; turn < 3; turn++) {
            const element = focused();
            if (element && !holds(element, target) && isEditable(element)) target = element;
            if (target === this) {
              if (!isField(this) && !this.isContentEditable) return 'other';
              if (!isEditable(this)) return 'readonly';
            }
            const kind = take(target), now = focused();
            if (holds(now, target)) return target === this ? kind : { moved: describe(target) };
            if (!now || !isEditable(now)) return { lost: now && now !== document.body ? describe(now) : '' };
          }
          return { lost: '' };
        }
        """
}
